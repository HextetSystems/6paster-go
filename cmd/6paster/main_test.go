package main

import (
	"net"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestHealthURL(t *testing.T) {
	for listen, want := range map[string]string{
		":8080":          "http://127.0.0.1:8080/health",
		"0.0.0.0:8080":   "http://127.0.0.1:8080/health",
		"[::]:8080":      "http://[::1]:8080/health",
		"[::1]:9000":     "http://[::1]:9000/health",
		"127.0.0.1:8081": "http://127.0.0.1:8081/health",
	} {
		got, err := healthURL(listen)
		if err != nil || got != want {
			t.Errorf("healthURL(%q) = %q, %v; want %q", listen, got, err, want)
		}
	}
	if _, err := healthURL("8080"); err == nil {
		t.Error("expected error for listen address without port")
	}
}

func TestHealthcheck(t *testing.T) {
	status := http.StatusOK
	body := "ok\n"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/health" {
			t.Errorf("path = %q", r.URL.Path)
		}
		w.WriteHeader(status)
		_, _ = w.Write([]byte(body))
	}))
	defer srv.Close()
	if err := healthcheck(srv.Listener.Addr().String()); err != nil {
		t.Fatalf("healthy server: %v", err)
	}
	status = http.StatusServiceUnavailable
	if err := healthcheck(srv.Listener.Addr().String()); err == nil {
		t.Error("expected error for 503")
	}
	status, body = http.StatusOK, "nope"
	if err := healthcheck(srv.Listener.Addr().String()); err == nil {
		t.Error("expected error for wrong body")
	}
	srv.Close()
	if err := healthcheck(net.JoinHostPort("127.0.0.1", "1")); err == nil {
		t.Error("expected error for closed port")
	}
}
