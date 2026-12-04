package gateway

import (
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"strings"
	"time"
)

const keepAliveEvery = 15 * time.Second

// Wire contract with the portal client (app/claimant/portal/lib/portal/gateway.ex):
//
//	GET  /requests, /requests/{name}, /provisioned, /catalogue   raw k8s JSON ({items: [...]} for lists)
//	GET  /events                                                 SSE: "event: <ADDED|MODIFIED|DELETED>", data {"kind","object"}
//	POST /requests, /requests/{name}/decisions                   user token in X-User-Token
//
// Every route except /healthz needs the shared bearer token in Authorization. A 401 with
// {"error":"user_token"} means the user's token is missing or rejected (re-login); any other
// 401 means the shared token was refused.

type server struct {
	store Store
	token [sha256.Size]byte
}

// New returns the gateway handler. token is the shared bearer token and must not be empty.
func New(store Store, token string) (http.Handler, error) {
	if token == "" {
		return nil, errors.New("gateway: shared bearer token must not be empty")
	}
	s := &server{store: store, token: sha256.Sum256([]byte(token))}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("ok\n")) })
	mux.HandleFunc("GET /requests", s.list(KindRequest, "ResourceRequestList"))
	mux.HandleFunc("GET /requests/{name}", s.get(KindRequest))
	mux.HandleFunc("GET /provisioned", s.list(KindProvisioned, "ProvisionedResourceList"))
	mux.HandleFunc("GET /catalogue", s.list(KindCatalogue, "ResourceCatalogueList"))
	mux.HandleFunc("GET /events", s.events)
	mux.HandleFunc("POST /requests", s.write)
	mux.HandleFunc("POST /requests/{name}/decisions", s.write)
	return logRequests(s.auth(mux)), nil
}

func (s *server) auth(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/healthz" {
			got, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
			sum := sha256.Sum256([]byte(got))
			if !ok || subtle.ConstantTimeCompare(sum[:], s.token[:]) != 1 {
				writeError(w, http.StatusUnauthorized, "gateway_token")
				return
			}
		}
		next.ServeHTTP(w, r)
	})
}

func (s *server) list(kind Kind, listKind string) http.HandlerFunc {
	return func(w http.ResponseWriter, _ *http.Request) {
		items := s.store.List(kind)
		if items == nil {
			items = []Object{}
		}
		writeJSON(w, http.StatusOK, Object{
			"apiVersion": "portal.example.com/v1",
			"kind":       listKind,
			"metadata":   Object{},
			"items":      items,
		})
	}
}

func (s *server) get(kind Kind) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		o, ok := s.store.Get(kind, r.PathValue("name"))
		if !ok {
			writeError(w, http.StatusNotFound, "not_found")
			return
		}
		writeJSON(w, http.StatusOK, o)
	}
}

// write is a placeholder until step 2: it enforces the user-token contract, then refuses.
// Writes will use ONLY the forwarded user token, never the gateway's own credentials.
func (s *server) write(w http.ResponseWriter, r *http.Request) {
	if strings.TrimSpace(r.Header.Get("X-User-Token")) == "" {
		writeError(w, http.StatusUnauthorized, "user_token")
		return
	}
	writeError(w, http.StatusNotImplemented, "not_implemented")
}

func (s *server) events(w http.ResponseWriter, r *http.Request) {
	fl, ok := w.(http.Flusher)
	if !ok {
		writeError(w, http.StatusInternalServerError, "streaming_unsupported")
		return
	}
	h := w.Header()
	h.Set("Content-Type", "text/event-stream")
	h.Set("Cache-Control", "no-cache")
	h.Set("X-Accel-Buffering", "no")
	_, _ = w.Write([]byte(": connected\n\n"))
	fl.Flush()

	ticker := time.NewTicker(keepAliveEvery)
	defer ticker.Stop()
	events := s.store.Watch(r.Context())
	for {
		select {
		case <-r.Context().Done():
			return
		case <-ticker.C:
			_, _ = w.Write([]byte(": keep-alive\n\n"))
		case ev, open := <-events:
			if !open {
				return
			}
			data, err := json.Marshal(Object{"kind": ev.Kind, "object": ev.Object})
			if err != nil {
				continue
			}
			_, _ = w.Write([]byte("event: " + ev.Type + "\ndata: "))
			_, _ = w.Write(data)
			_, _ = w.Write([]byte("\n\n"))
		}
		fl.Flush()
	}
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, code string) {
	writeJSON(w, status, Object{"error": code})
}

// logRequests logs method, path and status only: never headers, so no token can leak.
func logRequests(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		sw := &statusWriter{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(sw, r)
		log.Printf("%s %s %d", r.Method, r.URL.Path, sw.status)
	})
}

type statusWriter struct {
	http.ResponseWriter
	status int
}

func (w *statusWriter) WriteHeader(code int) { w.status = code; w.ResponseWriter.WriteHeader(code) }

// Flush keeps SSE working through the logging wrapper.
func (w *statusWriter) Flush() {
	if f, ok := w.ResponseWriter.(http.Flusher); ok {
		f.Flush()
	}
}
