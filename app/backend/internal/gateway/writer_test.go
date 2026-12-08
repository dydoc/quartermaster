package gateway

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"sync/atomic"
	"testing"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/client-go/rest"
)

type seen struct {
	method, path, auth, contentType string
	body                            []byte
}

// fakeAPI answers every request with status/body and records what it received.
func fakeAPI(t *testing.T, status int, resp string) (*K8sWriter, *[]seen) {
	t.Helper()
	var reqs []seen
	var n atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		reqs = append(reqs, seen{r.Method, r.URL.Path, r.Header.Get("Authorization"), r.Header.Get("Content-Type"), b})
		n.Add(1)
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		_, _ = w.Write([]byte(resp))
	}))
	t.Cleanup(srv.Close)
	w, err := NewK8sWriter(&rest.Config{Host: srv.URL})
	if err != nil {
		t.Fatal(err)
	}
	return w, &reqs
}

func TestPatchDecisionsRequest(t *testing.T) {
	w, reqs := fakeAPI(t, 200, `{"kind":"ResourceRequest"}`)
	dec := []json.RawMessage{json.RawMessage(`{"approver":"a","timestamp":"t","action":"approve"}`)}
	out, err := w.PatchDecisions(context.Background(), "user-tok", DecisionsPatch{
		Namespace: "portal", Name: "rr-1", ResourceVersion: "42", StageIndex: 1, Stage: "stage-b", Decisions: dec,
	})
	if err != nil || out["kind"] != "ResourceRequest" {
		t.Fatalf("out=%v err=%v", out, err)
	}
	if len(*reqs) != 1 {
		t.Fatalf("%d requests, want 1", len(*reqs))
	}
	r := (*reqs)[0]
	if r.method != "PATCH" || r.path != "/apis/portal.example.com/v1/namespaces/portal/resourcerequests/rr-1/status" {
		t.Errorf("%s %s", r.method, r.path)
	}
	if r.auth != "Bearer user-tok" || r.contentType != "application/json-patch+json" {
		t.Errorf("auth=%q ct=%q", r.auth, r.contentType)
	}
	var got []map[string]any
	if err := json.Unmarshal(r.body, &got); err != nil {
		t.Fatal(err)
	}
	want := []map[string]any{
		{"op": "test", "path": "/metadata/resourceVersion", "value": "42"},
		{"op": "test", "path": "/status/approvalStages/1/name", "value": "stage-b"},
		{"op": "add", "path": "/status/approvalStages/1/decisions", "value": []any{map[string]any{"approver": "a", "timestamp": "t", "action": "approve"}}},
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("patch = %s", r.body)
	}
}

func TestPatchDecisionsConflictIsNotRetried(t *testing.T) {
	w, reqs := fakeAPI(t, 409, `{"kind":"Status","apiVersion":"v1","status":"Failure","reason":"Conflict","code":409}`)
	_, err := w.PatchDecisions(context.Background(), "tok", DecisionsPatch{
		Namespace: "portal", Name: "rr-1", ResourceVersion: "1", StageIndex: 0, Stage: "s", Decisions: []json.RawMessage{json.RawMessage(`{}`)},
	})
	if !apierrors.IsConflict(err) {
		t.Fatalf("err = %v, want conflict", err)
	}
	if len(*reqs) != 1 {
		t.Errorf("%d requests, want 1 (no retry)", len(*reqs))
	}
}

func TestPatchDecisionsNeedsUserToken(t *testing.T) {
	w, reqs := fakeAPI(t, 200, `{}`)
	_, err := w.PatchDecisions(context.Background(), " ", DecisionsPatch{})
	if err != ErrUserToken || len(*reqs) != 0 {
		t.Errorf("err=%v reqs=%d", err, len(*reqs))
	}
}
