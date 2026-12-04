// Command gateway is the HTTP/JSON + SSE front for the Phoenix portal (ADR 0001).
//
// Step 1 (this file): canned responses from the fixtures directory, so the portal can
// integrate before the informer exists.
//
//	GATEWAY_TOKEN   shared bearer token the portal sends (required, never logged)
//	GATEWAY_ADDR    listen address (default 127.0.0.1:8090: loopback only)
//	FIXTURES_DIR    canned objects (default ../../dev/fixtures, relative to app/backend)
package main

import (
	"errors"
	"log"
	"net/http"
	"os"
	"time"

	"github.com/dydoc/quartermaster/app/backend/internal/gateway"
)

func main() {
	token := os.Getenv("GATEWAY_TOKEN")
	if token == "" {
		log.Fatal("GATEWAY_TOKEN is required (the portal's dev default is dev-gateway-token)")
	}
	dir := env("FIXTURES_DIR", "../../dev/fixtures")
	store, err := gateway.LoadCanned(dir)
	if err != nil {
		log.Fatalf("load fixtures: %v", err)
	}
	h, err := gateway.New(store, token)
	if err != nil {
		log.Fatal(err)
	}
	// No WriteTimeout: /events is a long-lived stream.
	srv := &http.Server{Addr: env("GATEWAY_ADDR", "127.0.0.1:8090"), Handler: h, ReadHeaderTimeout: 10 * time.Second}
	log.Printf("gateway (canned fixtures from %s) listening on %s", dir, srv.Addr)
	if err := srv.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {
		log.Fatal(err)
	}
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}
