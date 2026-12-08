package gateway

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"reflect"
	"testing"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/runtime/schema"
)

// fakeWriter records what the handler forwards and answers with a canned result.
type fakeWriter struct {
	token string
	got   *DecisionsPatch
	out   Object
	err   error
}

func (f *fakeWriter) CreateRequest(context.Context, string, Object) (Object, error) {
	return nil, nil
}

func (f *fakeWriter) PatchDecisions(_ context.Context, token string, p DecisionsPatch) (Object, error) {
	f.token, f.got = token, &p
	return f.out, f.err
}

func postDecision(t *testing.T, w Writer, userToken string, body any) (int, Object) {
	t.Helper()
	h, err := New(mustStore(t), testToken, WithWriter(w))
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := json.Marshal(body)
	req := httptest.NewRequest("POST", "/requests/rr-1/decisions", bytes.NewReader(raw))
	req.Header.Set("Authorization", "Bearer "+testToken)
	if userToken != "" {
		req.Header.Set("X-User-Token", userToken)
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	var out Object
	_ = json.Unmarshal(rec.Body.Bytes(), &out)
	return rec.Code, out
}

func validBody() map[string]any {
	return map[string]any{
		"namespace": "portal", "resourceVersion": "42", "stageIndex": 1, "stage": "stage-b",
		"decisions": []any{map[string]any{"approver": "approver-a", "timestamp": "2026-01-01T00:00:00Z", "action": "approve"}},
	}
}

func TestDecisionBodyValidation(t *testing.T) {
	cases := map[string]struct {
		mutate func(map[string]any)
		want   string
	}{
		"no namespace":        {func(b map[string]any) { delete(b, "namespace") }, "namespace_required"},
		"no resourceVersion":  {func(b map[string]any) { delete(b, "resourceVersion") }, "invalid_decision"},
		"no stage":            {func(b map[string]any) { delete(b, "stage") }, "invalid_decision"},
		"no stageIndex":       {func(b map[string]any) { delete(b, "stageIndex") }, "invalid_decision"},
		"negative stageIndex": {func(b map[string]any) { b["stageIndex"] = -1 }, "invalid_decision"},
		"no decisions":        {func(b map[string]any) { delete(b, "decisions") }, "invalid_decision"},
		"decisions not list":  {func(b map[string]any) { b["decisions"] = "x" }, "invalid_body"},
		"empty decisions":     {func(b map[string]any) { b["decisions"] = []any{} }, "invalid_decision"},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			fw := &fakeWriter{}
			b := validBody()
			c.mutate(b)
			code, body := postDecision(t, fw, "u", b)
			if code != http.StatusBadRequest || body["error"] != c.want {
				t.Errorf("got %d %v, want 400 %s", code, body, c.want)
			}
			if fw.got != nil {
				t.Error("writer was called")
			}
		})
	}
}

func TestDecisionForwardedAsIs(t *testing.T) {
	fw := &fakeWriter{out: Object{"kind": "ResourceRequest"}}
	// Opaque entries: the gateway must not stamp, rewrite or validate them.
	b := validBody()
	b["decisions"] = []any{map[string]any{"approver": "whoever", "anything": 1}, "not-an-object"}
	code, body := postDecision(t, fw, "tok", b)
	if code != http.StatusOK || body["kind"] != "ResourceRequest" {
		t.Fatalf("got %d %v", code, body)
	}
	if fw.token != "tok" {
		t.Errorf("token = %q", fw.token)
	}
	want := DecisionsPatch{
		Namespace: "portal", Name: "rr-1", ResourceVersion: "42", StageIndex: 1, Stage: "stage-b",
		Decisions: []json.RawMessage{json.RawMessage(`{"anything":1,"approver":"whoever"}`), json.RawMessage(`"not-an-object"`)},
	}
	if !reflect.DeepEqual(*fw.got, want) {
		t.Errorf("forwarded %+v, want %+v", *fw.got, want)
	}
}

func TestDecisionFailuresPassThrough(t *testing.T) {
	for name, c := range map[string]struct {
		err      error
		wantCode int
		wantErr  string
	}{
		"conflict":     {apierrors.NewConflict(schema.GroupResource{Resource: "resourcerequests"}, "rr-1", errors.New("stale")), 409, "conflict"},
		"unauthorized": {apierrors.NewUnauthorized("expired"), 401, "user_token"},
		"denied":       {apierrors.NewForbidden(schema.GroupResource{Resource: "resourcerequests"}, "rr-1", errors.New("policy")), 403, "forbidden"},
	} {
		t.Run(name, func(t *testing.T) {
			code, body := postDecision(t, &fakeWriter{err: c.err}, "tok", validBody())
			if code != c.wantCode || body["error"] != c.wantErr {
				t.Errorf("got %d %v", code, body)
			}
		})
	}
}
