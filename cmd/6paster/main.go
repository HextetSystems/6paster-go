package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/HextetSystems/6paster-go/internal/config"
	"github.com/HextetSystems/6paster-go/internal/storage"
	"github.com/HextetSystems/6paster-go/internal/version"
	"github.com/HextetSystems/6paster-go/internal/web"
)

const usage = `Usage:
  6paster serve [--config config.yaml]
  6paster migrate [--config config.yaml]
  6paster healthcheck [--config config.yaml]
  6paster version`

func main() {
	if err := run(os.Args[1:]); err != nil {
		slog.Error("6paster stopped", "error", err)
		os.Exit(1)
	}
}

func run(args []string) error {
	if len(args) == 0 {
		return errors.New(usage)
	}
	fs := flag.NewFlagSet(args[0], flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	configPath := fs.String("config", "config.yaml", "path to YAML configuration")
	if err := fs.Parse(args[1:]); err != nil {
		return err
	}
	configExplicit := false
	fs.Visit(func(f *flag.Flag) {
		if f.Name == "config" {
			configExplicit = true
		}
	})
	if fs.NArg() != 0 {
		return fmt.Errorf("unexpected arguments: %v\n%s", fs.Args(), usage)
	}
	if args[0] != "serve" && args[0] != "migrate" && args[0] != "healthcheck" {
		if args[0] == "version" {
			fmt.Printf("6paster %s (commit %s, built %s)\n", version.Version, version.Commit, version.Date)
			return nil
		}
		return fmt.Errorf("unknown command %q\n%s", args[0], usage)
	}

	var cfg config.Config
	var err error
	if configExplicit {
		cfg, err = config.Load(*configPath)
	} else {
		cfg, err = config.LoadOptional(*configPath)
	}
	if err != nil {
		return err
	}
	if args[0] == "healthcheck" {
		// Probes the local listener only; it must not need the database, so
		// container health checks work without a shell or wget.
		return healthcheck(cfg.Server.Listen)
	}
	db, dialect, err := storage.Open(cfg.Database)
	if err != nil {
		return err
	}
	defer db.Close()
	store := storage.New(db, dialect)

	switch args[0] {
	case "migrate":
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		if err := store.Migrate(ctx); err != nil {
			return fmt.Errorf("migrate database: %w", err)
		}
		slog.Info("database migrations complete", "driver", cfg.Database.Driver)
		return nil
	case "serve":
		return serve(cfg, store)
	}
	return nil
}

// healthURL returns the loopback URL of the /health endpoint for a server
// listen address. Wildcard and empty hosts probe the loopback of the same
// address family.
func healthURL(listen string) (string, error) {
	host, port, err := net.SplitHostPort(listen)
	if err != nil {
		return "", fmt.Errorf("parse listen address %q: %w", listen, err)
	}
	if ip := net.ParseIP(host); host == "" || (ip != nil && ip.IsUnspecified()) {
		host = "127.0.0.1"
		if ip != nil && ip.To4() == nil {
			host = "::1"
		}
	}
	return "http://" + net.JoinHostPort(host, port) + "/health", nil
}

func healthcheck(listen string) error {
	target, err := healthURL(listen)
	if err != nil {
		return err
	}
	client := &http.Client{Timeout: 3 * time.Second}
	resp, err := client.Get(target)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 16))
	if err != nil {
		return err
	}
	if resp.StatusCode != http.StatusOK || string(body) != "ok\n" {
		return fmt.Errorf("unhealthy: status %d body %q", resp.StatusCode, body)
	}
	return nil
}

func serve(cfg config.Config, store *storage.Store) error {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	if err := store.CheckSchema(ctx); err != nil {
		return fmt.Errorf("database is not migrated (run `6paster migrate` with the same configuration): %w", err)
	}
	if err := store.Cleanup(ctx, time.Now().UTC()); err != nil {
		return fmt.Errorf("initial cleanup: %w", err)
	}

	handler, err := web.New(cfg, store, slog.Default())
	if err != nil {
		return err
	}
	server := &http.Server{
		Addr:              cfg.Server.Listen,
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       2 * time.Minute,
	}

	go cleanupLoop(ctx, store, cfg.Cleanup.Interval.Duration)
	errCh := make(chan error, 1)
	go func() {
		slog.Info("listening", "address", cfg.Server.Listen, "base_path", cfg.Server.BasePath)
		errCh <- server.ListenAndServe()
	}()

	select {
	case err := <-errCh:
		if !errors.Is(err, http.ErrServerClosed) {
			return err
		}
		return nil
	case <-ctx.Done():
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		return server.Shutdown(shutdownCtx)
	}
}

func cleanupLoop(ctx context.Context, store *storage.Store, interval time.Duration) {
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case now := <-ticker.C:
			cleanupCtx, cancel := context.WithTimeout(ctx, time.Minute)
			err := store.Cleanup(cleanupCtx, now.UTC())
			cancel()
			if err != nil && !errors.Is(err, context.Canceled) {
				slog.Error("database cleanup failed", "error", err)
			}
		}
	}
}
