package gateway

import (
	"bufio"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	portalv1 "github.com/dydoc/quartermaster/app/backend/api/v1"
)

const (
	testToken   = "test-shared-token"
	fixturesDir = "../../../../dev/fixtures"
)

func newServer(t *testing.T) *httptest.Server {
	t.Helper()
	store, err := LoadCanned(fixturesDir)
	if err != nil {
		t.Fatal(err)
	}
	h, err := New(store, testToken)
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(h)
	t.Cleanup(srv.Close)
	return srv
}

func do(t *testing.T, method, url string, headers map[string]string) (*http.Response, Object) {
	t.Helper()
	req, _ := http.NewRequest(method, url, nil)
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var body Object
	_ = json.NewDecoder(resp.Body).Decode(&body)
	return resp, body
}

func bearer() map[string]string { return map[string]string{"Authorization": "Bearer " + testToken} }

func TestSharedTokenRequired(t *testing.T) {
	srv := newServer(t)
	for name, h := range map[string]map[string]string{
		"missing": nil,
		"wrong":   {"Authorization": "Bearer nope"},
		"scheme":  {"Authorization": testToken},
	} {
		resp, body := do(t, "GET", srv.URL+"/requests", h)
		if resp.StatusCode != 401 || body["error"] != "gateway_token" {
			t.Errorf("%s: got %d %v, want 401 gateway_token", name, resp.StatusCode, body)
		}
	}
	if resp, _ := do(t, "GET", srv.URL+"/healthz", nil); resp.StatusCode != 200 {
		t.Errorf("healthz should be open, got %d", resp.StatusCode)
	}
}

func TestNewRejectsEmptyToken(t *testing.T) {
	if _, err := New(&Canned{}, ""); err == nil {
		t.Fatal("empty token must be refused")
	}
}

func TestLists(t *testing.T) {
	srv := newServer(t)
	for path, kind := range map[string]string{
		"/requests":    "ResourceRequestList",
		"/provisioned": "ProvisionedResourceList",
		"/catalogue":   "ResourceCatalogueList",
	} {
		resp, body := do(t, "GET", srv.URL+path, bearer())
		items, _ := body["items"].([]any)
		if resp.StatusCode != 200 || body["kind"] != kind || len(items) == 0 {
			t.Errorf("%s: %d kind=%v items=%d", path, resp.StatusCode, body["kind"], len(items))
		}
		if body["apiVersion"] != portalv1.GroupVersion.String() {
			t.Errorf("%s: apiVersion=%v, want %s", path, body["apiVersion"], portalv1.GroupVersion)
		}
	}
}

func TestGetRequest(t *testing.T) {
	srv := newServer(t)
	_, list := do(t, "GET", srv.URL+"/requests", bearer())
	name := Name(list["items"].([]any)[0].(map[string]any))

	resp, body := do(t, "GET", srv.URL+"/requests/"+name, bearer())
	if resp.StatusCode != 200 || body["kind"] != "ResourceRequest" {
		t.Fatalf("got %d %v", resp.StatusCode, body)
	}
	resp, body = do(t, "GET", srv.URL+"/requests/does-not-exist", bearer())
	if resp.StatusCode != 404 || body["error"] != "not_found" {
		t.Errorf("got %d %v", resp.StatusCode, body)
	}
}

func TestWritesNeedUserToken(t *testing.T) {
	srv := newServer(t)
	for _, path := range []string{"/requests", "/requests/x/decisions"} {
		resp, body := do(t, "POST", srv.URL+path, bearer())
		if resp.StatusCode != 401 || body["error"] != "user_token" {
			t.Errorf("%s without user token: %d %v", path, resp.StatusCode, body)
		}
		h := bearer()
		h["X-User-Token"] = "u"
		resp, _ = do(t, "POST", srv.URL+path, h)
		if resp.StatusCode != http.StatusNotImplemented {
			t.Errorf("%s with user token: %d, want 501 until step 2", path, resp.StatusCode)
		}
	}
}

func TestEventsReplaysFixturesAsAdded(t *testing.T) {
	srv := newServer(t)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, "GET", srv.URL+"/events", nil)
	req.Header.Set("Authorization", "Bearer "+testToken)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if ct := resp.Header.Get("Content-Type"); ct != "text/event-stream" {
		t.Fatalf("content-type %q", ct)
	}

	want := len(mustStore(t).List(KindRequest)) + len(mustStore(t).List(KindProvisioned)) + len(mustStore(t).List(KindCatalogue))
	sc := bufio.NewScanner(resp.Body)
	sc.Buffer(make([]byte, 1<<20), 1<<20)
	var evType string
	got := 0
	for got < want && sc.Scan() {
		line := sc.Text()
		switch {
		case strings.HasPrefix(line, "event: "):
			evType = strings.TrimPrefix(line, "event: ")
		case strings.HasPrefix(line, "data: "):
			var obj Object
			if err := json.Unmarshal([]byte(strings.TrimPrefix(line, "data: ")), &obj); err != nil {
				t.Fatal(err)
			}
			if evType != "ADDED" || KindOf(obj) == "" || Name(obj) == "" {
				t.Fatalf("bad event %q %+v", evType, obj)
			}
			got++
		}
	}
	if got != want {
		t.Fatalf("got %d events, want %d (%v)", got, want, sc.Err())
	}
}

func mustStore(t *testing.T) *Canned {
	t.Helper()
	s, err := LoadCanned(fixturesDir)
	if err != nil {
		t.Fatal(err)
	}
	return s
}
