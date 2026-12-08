// Command gateway is the HTTP/JSON + SSE front for the Phoenix portal (ADR 0001).
//
// It keeps an informer cache of the portal CRDs (own credentials, read-only) and performs writes
// with the user's forwarded token only.
//
//	GATEWAY_TOKEN        shared bearer token the portal sends (required, never logged)
//	GATEWAY_ADDR         listen address (default 127.0.0.1:8090: loopback only)
//	GATEWAY_K8S_API      API server URL; with GATEWAY_K8S_TOKEN, used instead of in-cluster config
//	GATEWAY_K8S_TOKEN    bearer token of the gateway's own ServiceAccount (read-only)
//	GATEWAY_K8S_CA_FILE  CA bundle to verify the API server (TLS is always verified)
//	GATEWAY_CANNED=true  serve fixtures from FIXTURES_DIR instead (no cluster; writes answer 501)
//	FIXTURES_DIR         canned objects (default ../../dev/fixtures, relative to app/backend)
//
// Without the GATEWAY_K8S_* pair the config is the in-cluster ServiceAccount. It never reads
// KUBECONFIG: that is a human's credentials, not the gateway's own read-only identity.
package main

import (
	"context"
	"errors"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"k8s.io/client-go/rest"

	"github.com/dydoc/quartermaster/app/backend/internal/gateway"
)

func main() {
	token := os.Getenv("GATEWAY_TOKEN")
	if token == "" {
		log.Fatal("GATEWAY_TOKEN is required (the portal's dev default is dev-gateway-token)")
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	var (
		store gateway.Store
		opts  []gateway.Option
		mode  string
	)
	if os.Getenv("GATEWAY_CANNED") == "true" {
		dir := env("FIXTURES_DIR", "../../dev/fixtures")
		c, err := gateway.LoadCanned(dir)
		if err != nil {
			log.Fatalf("load fixtures: %v", err)
		}
		store, mode = c, "canned fixtures from "+dir
	} else {
		cfg, err := k8sConfig()
		if err != nil {
			log.Fatalf("kubernetes config: %v", err)
		}
		syncCtx, cancel := context.WithTimeout(ctx, 30*time.Second)
		inf, err := gateway.NewInformer(syncCtx, cfg, 10*time.Minute)
		cancel()
		if err != nil {
			log.Fatalf("informer: %v", err)
		}
		w, err := gateway.NewK8sWriter(cfg, inf)
		if err != nil {
			log.Fatal(err)
		}
		store, opts, mode = inf, []gateway.Option{gateway.WithWriter(w)}, "informer on "+cfg.Host
	}
	h, err := gateway.New(store, token, opts...)
	if err != nil {
		log.Fatal(err)
	}
	// No WriteTimeout: /events is a long-lived stream.
	srv := &http.Server{Addr: env("GATEWAY_ADDR", "127.0.0.1:8090"), Handler: h, ReadHeaderTimeout: 10 * time.Second}
	go func() {
		<-ctx.Done()
		shutdown, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(shutdown)
	}()
	log.Printf("gateway (%s) listening on %s", mode, srv.Addr)
	if err := srv.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {
		log.Fatal(err)
	}
}

// k8sConfig returns the gateway's own credentials: the explicit env triple, else the in-cluster ServiceAccount.
func k8sConfig() (*rest.Config, error) {
	if api, tok := os.Getenv("GATEWAY_K8S_API"), os.Getenv("GATEWAY_K8S_TOKEN"); api != "" && tok != "" {
		return &rest.Config{
			Host:            api,
			BearerToken:     tok,
			TLSClientConfig: rest.TLSClientConfig{CAFile: os.Getenv("GATEWAY_K8S_CA_FILE")},
		}, nil
	}
	return rest.InClusterConfig()
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}
