package gateway

// Integration tests against a real kube-apiserver (envtest): the informer store, user-token writes
// and the race-safe decision append. Skipped when KUBEBUILDER_ASSETS is unset.

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	rbacv1 "k8s.io/api/rbac/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/client-go/kubernetes/scheme"
	"k8s.io/client-go/rest"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/envtest"
	"sigs.k8s.io/yaml"
)

// tokens are the static tokens the test apiserver accepts, one per user.
var tokens = map[string]string{}

var (
	envCfg     *rest.Config
	adminC     client.Client
	skipReason string
)

// fakeJWT is accepted by the apiserver as an opaque static token and carries the claims the
// gateway reads.
func fakeJWT(user string, exp time.Time) string {
	enc := base64.RawURLEncoding.EncodeToString
	payload, _ := json.Marshal(map[string]any{"preferred_username": user, "exp": exp.Unix()})
	return enc([]byte(`{"alg":"none"}`)) + "." + enc(payload) + "." + enc([]byte("sig"))
}

func TestMain(m *testing.M) {
	if os.Getenv("KUBEBUILDER_ASSETS") == "" {
		skipReason = "KUBEBUILDER_ASSETS unset (make test sets it)"
		os.Exit(m.Run())
	}
	exp := time.Now().Add(time.Hour)
	for _, u := range []string{"alice", "approver-a", "approver-b", "mallory"} {
		tokens[u] = fakeJWT(u, exp)
	}
	tokenFile := filepath.Join(os.TempDir(), fmt.Sprintf("gw-tokens-%d.csv", os.Getpid()))
	var buf bytes.Buffer
	groups := map[string]string{"approver-a": "approvers-a", "approver-b": "approvers-b"}
	for _, u := range []string{"alice", "approver-a", "approver-b", "mallory"} {
		fmt.Fprintf(&buf, "%s,%s,%s,%q\n", tokens[u], u, u, groups[u])
	}
	if err := os.WriteFile(tokenFile, buf.Bytes(), 0o600); err != nil {
		panic(err)
	}
	env := &envtest.Environment{
		CRDDirectoryPaths:     []string{filepath.Join("..", "..", "..", "..", "dev", "crds")},
		ErrorIfCRDPathMissing: true,
	}
	env.ControlPlane.GetAPIServer().Configure().Set("token-auth-file", tokenFile)
	var err error
	envCfg, err = env.Start()
	if err != nil {
		panic(err)
	}
	adminC, err = client.New(envCfg, client.Options{Scheme: scheme.Scheme})
	if err != nil {
		panic(err)
	}
	code := m.Run()
	_ = env.Stop()
	_ = os.Remove(tokenFile)
	os.Exit(code)
}

func requireEnv(t *testing.T) {
	t.Helper()
	if skipReason != "" {
		t.Skip(skipReason)
	}
}

func mustCreate(t *testing.T, o client.Object) {
	t.Helper()
	if err := adminC.Create(context.Background(), o); err != nil {
		t.Fatal(err)
	}
}

func loadFixture(t *testing.T, rel string) *unstructured.Unstructured {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(fixturesDir, rel))
	if err != nil {
		t.Fatal(err)
	}
	u := &unstructured.Unstructured{}
	if err := yaml.Unmarshal(b, &u.Object); err != nil {
		t.Fatal(err)
	}
	return u
}

// applyFixture creates the object, then writes its status through the subresource as the controller
// (the status policy forbids everyone else from setting phase or stage state; the controller may write all portal CRDs).
func applyFixture(t *testing.T, rel string) *unstructured.Unstructured {
	t.Helper()
	u := loadFixture(t, rel)
	status, hasStatus, _ := unstructured.NestedMap(u.Object, "status")
	mustCreate(t, u)
	if hasStatus {
		_ = unstructured.SetNestedMap(u.Object, status, "status")
		if err := clientAs(t, controllerUser).Status().Update(context.Background(), u); err != nil {
			t.Fatal(err)
		}
	}
	return u
}

func setupCluster(t *testing.T) {
	t.Helper()
	requireEnv(t)
	setupAdmission(t)
	ctx := context.Background()
	if err := adminC.Get(ctx, client.ObjectKey{Name: "portal"}, &corev1.Namespace{}); err == nil {
		return
	}
	mustCreate(t, &corev1.Namespace{ObjectMeta: metav1.ObjectMeta{Name: "portal"}})
	applyFixture(t, "10-catalogue.yaml")
	applyFixture(t, "20-provisioned.yaml")
	applyFixture(t, "requests/rr-pending.yaml")
	bind := func(name string, role rbacv1.PolicyRule, user string) {
		mustCreate(t, &rbacv1.Role{ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "portal"}, Rules: []rbacv1.PolicyRule{role}})
		mustCreate(t, &rbacv1.RoleBinding{
			ObjectMeta: metav1.ObjectMeta{Name: name, Namespace: "portal"},
			RoleRef:    rbacv1.RoleRef{APIGroup: "rbac.authorization.k8s.io", Kind: "Role", Name: name},
			Subjects:   []rbacv1.Subject{{APIGroup: "rbac.authorization.k8s.io", Kind: "User", Name: user}},
		})
	}
	bind("requester", rbacv1.PolicyRule{APIGroups: []string{"portal.example.com"}, Resources: []string{"resourcerequests"}, Verbs: []string{"create"}}, "alice")
	for _, a := range []string{"approver-a", "approver-b"} {
		bind(a, rbacv1.PolicyRule{APIGroups: []string{"portal.example.com"}, Resources: []string{"resourcerequests/status"}, Verbs: []string{"patch"}}, a)
	}
}

func startGateway(t *testing.T) (*httptest.Server, *Informer) {
	t.Helper()
	setupCluster(t)
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	// The informer uses the admin config: the point of the tests is that writes never do.
	inf, err := NewInformer(ctx, envCfg, 0)
	if err != nil {
		t.Fatal(err)
	}
	w, err := NewK8sWriter(envCfg)
	if err != nil {
		t.Fatal(err)
	}
	h, err := New(inf, testToken, WithWriter(w))
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(h)
	t.Cleanup(srv.Close)
	return srv, inf
}

func post(t *testing.T, srv *httptest.Server, path, userToken string, body any) (int, Object) {
	t.Helper()
	b, _ := json.Marshal(body)
	req, _ := http.NewRequest(http.MethodPost, srv.URL+path, bytes.NewReader(b))
	req.Header.Set("Authorization", "Bearer "+testToken)
	if userToken != "" {
		req.Header.Set("X-User-Token", userToken)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	var out Object
	_ = json.Unmarshal(raw, &out)
	return resp.StatusCode, out
}

func newRequestObj(t *testing.T, name string) Object {
	o := loadFixture(t, "requests/rr-pending.yaml").Object
	delete(o, "status")
	o["metadata"] = Object{"name": name, "namespace": "portal"}
	return o
}

func TestInformerStoreAndWatch(t *testing.T) {
	_, inf := startGateway(t)
	if len(inf.List(KindCatalogue)) != 1 || len(inf.List(KindProvisioned)) != 1 {
		t.Fatalf("catalogue/provisioned not cached: %d/%d", len(inf.List(KindCatalogue)), len(inf.List(KindProvisioned)))
	}
	o, ok := inf.Get(KindRequest, "rr-pending")
	if !ok || KindOf(o) != KindRequest {
		t.Fatalf("rr-pending not cached: %v", o)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	events := inf.Watch(ctx)
	seen := map[Kind]bool{}
	for len(seen) < len(Kinds) { // replay: one ADDED per kind first
		ev := <-events
		if ev.Type != EventAdded {
			t.Fatalf("replay event = %s", ev.Type)
		}
		seen[ev.Kind] = true
	}
	live := loadFixture(t, "requests/rr-pending.yaml")
	live.SetName("rr-live")
	live.SetResourceVersion("")
	delete(live.Object, "status")
	mustCreate(t, live)
	for ev := range events {
		if ev.Kind == KindRequest && Name(ev.Object) == "rr-live" {
			if ev.Type != EventAdded {
				t.Fatalf("live event = %s", ev.Type)
			}
			return
		}
	}
	t.Fatal("no live event for rr-live")
}

func TestCreateRequestAsUser(t *testing.T) {
	srv, _ := startGateway(t)
	alice := tokens["alice"]

	if code, body := post(t, srv, "/requests", alice, newRequestObj(t, "rr-created")); code != http.StatusCreated {
		t.Fatalf("alice create = %d %v", code, body)
	}
	// Mallory holds no create verb. The gateway's own (admin, here) credentials must not rescue her.
	if code, body := post(t, srv, "/requests", tokens["mallory"], newRequestObj(t, "rr-mallory")); code != http.StatusForbidden {
		t.Fatalf("mallory create = %d %v, want 403 (no fallback to the gateway's identity)", code, body)
	}
	if code, body := post(t, srv, "/requests", "not-a-known-token", newRequestObj(t, "rr-bad")); code != http.StatusUnauthorized || body["error"] != "user_token" {
		t.Fatalf("unknown token = %d %v, want 401 user_token", code, body)
	}
	noNS := newRequestObj(t, "rr-nons")
	delete(noNS["metadata"].(Object), "namespace")
	if code, body := post(t, srv, "/requests", alice, noNS); code != http.StatusBadRequest || body["error"] != "namespace_required" {
		t.Fatalf("no namespace = %d %v", code, body)
	}
}

func TestAppendDecision(t *testing.T) {
	srv, inf := startGateway(t)
	a := tokens["approver-a"]
	b := tokens["approver-b"]

	code, body := post(t, srv, "/requests", tokens["alice"], newRequestObj(t, "rr-decide"))
	if code != http.StatusCreated {
		t.Fatalf("create = %d %v", code, body)
	}
	// The controller owns initial status; seed the stages the way it would.
	u := &unstructured.Unstructured{Object: body}
	_ = unstructured.SetNestedSlice(u.Object, []any{
		map[string]any{"name": "stage-a", "state": "active"},
		map[string]any{"name": "stage-b", "state": "active"}, // both active: approvers write concurrently
	}, "status", "approvalStages")
	_ = unstructured.SetNestedField(u.Object, "pending", "status", "phase")
	if err := clientAs(t, controllerUser).Status().Update(context.Background(), u); err != nil {
		t.Fatal(err)
	}
	waitFor(t, func() bool {
		o, ok := inf.Get(KindRequest, "rr-decide")
		s, _, _ := unstructured.NestedSlice(o, "status", "approvalStages")
		return ok && len(s) == 2
	})

	// body is what the portal sends: the rv it last saw plus the stage's full new decisions list.
	rv := func() string {
		var cur unstructured.Unstructured
		cur.SetAPIVersion("portal.example.com/v1")
		cur.SetKind("ResourceRequest")
		if err := adminC.Get(context.Background(), client.ObjectKey{Namespace: "portal", Name: "rr-decide"}, &cur); err != nil {
			t.Fatal(err)
		}
		return cur.GetResourceVersion()
	}
	mkBody := func(rv string, idx int, stage, approver string) Object {
		return Object{"namespace": "portal", "resourceVersion": rv, "stageIndex": idx, "stage": stage,
			"decisions": []any{Object{"approver": approver, "timestamp": "2026-12-08T10:00:00Z", "action": "approve"}}}
	}
	path := "/requests/rr-decide/decisions"

	// Concurrent decisions on different stages from the same resourceVersion: exactly one lands, the
	// other is refused as stale (never clobbers). The loser retries with a fresh rv and lands too.
	start := rv()
	var wg sync.WaitGroup
	codes := make([]int, 2)
	for i, c := range []struct{ tok, stage, who string }{{a, "stage-a", "approver-a"}, {b, "stage-b", "approver-b"}} {
		wg.Add(1)
		go func() {
			defer wg.Done()
			codes[i], _ = post(t, srv, path, c.tok, mkBody(start, i, c.stage, c.who))
		}()
	}
	wg.Wait()
	// A failed JSON-patch "test" is answered 422 by the apiserver, not 409; the portal treats both
	// as "stale, re-read".
	isStale := func(c int) bool { return c == http.StatusConflict || c == http.StatusUnprocessableEntity }
	if !(codes[0] == 200 && isStale(codes[1])) && !(isStale(codes[0]) && codes[1] == 200) {
		t.Fatalf("concurrent decisions = %v, want one 200 and one stale (409/422)", codes)
	}
	loser := 0
	if codes[1] != 200 {
		loser = 1
	}
	lc := []struct{ tok, stage, who string }{{a, "stage-a", "approver-a"}, {b, "stage-b", "approver-b"}}[loser]
	if code, out := post(t, srv, path, lc.tok, mkBody(rv(), loser, lc.stage, lc.who)); code != http.StatusOK {
		t.Fatalf("retry with fresh rv = %d %v", code, out)
	}
	var got portalDecisions
	got.U.SetAPIVersion("portal.example.com/v1")
	got.U.SetKind("ResourceRequest")
	if err := adminC.Get(context.Background(), client.ObjectKey{Namespace: "portal", Name: "rr-decide"}, &got.U); err != nil {
		t.Fatal(err)
	}
	for stage, approver := range map[string]string{"stage-a": "approver-a", "stage-b": "approver-b"} {
		if d := got.decisions(stage); len(d) != 1 || d[0]["approver"] != approver || d[0]["action"] != "approve" {
			t.Fatalf("%s decisions = %v, want one by %s", stage, d, approver)
		}
	}

	// Stale rv and a stage name that no longer matches its index are refused by Kubernetes (the
	// bare 422 of a failed JSON-patch test), not retried by the gateway.
	if code, _ := post(t, srv, path, a, mkBody(start, 0, "stage-a", "approver-a")); code != http.StatusConflict && code != http.StatusUnprocessableEntity {
		t.Fatalf("stale rv = %d, want 409/422", code)
	}
	if code, _ := post(t, srv, path, a, mkBody(rv(), 0, "stage-b", "approver-a")); code != http.StatusConflict && code != http.StatusUnprocessableEntity {
		t.Fatalf("stage/index mismatch = %d, want 409/422", code)
	}
	// The gateway stamps nothing: a forged approver reaches the cluster and the policy refuses it.
	if code, _ := post(t, srv, path, a, mkBody(rv(), 0, "stage-a", "approver-b")); code != http.StatusForbidden && code != http.StatusUnprocessableEntity {
		t.Fatalf("forged approver = %d, want admission denial", code)
	}
	// Envelope errors never reach Kubernetes.
	bad := mkBody(rv(), 0, "stage-a", "approver-a")
	delete(bad, "namespace")
	if code, out := post(t, srv, path, a, bad); code != http.StatusBadRequest || out["error"] != "namespace_required" {
		t.Fatalf("no namespace = %d %v", code, out)
	}
	if code, out := post(t, srv, path, "", mkBody(rv(), 0, "stage-a", "approver-a")); code != http.StatusUnauthorized || out["error"] != "user_token" {
		t.Fatalf("no token = %d %v", code, out)
	}
	// A token the apiserver does not know: its 401 becomes {error:user_token}.
	if code, out := post(t, srv, path, "not-a-known-token", mkBody(rv(), 0, "stage-a", "approver-a")); code != http.StatusUnauthorized || out["error"] != "user_token" {
		t.Fatalf("unknown token = %d %v", code, out)
	}
	// A user without the patch verb is refused by Kubernetes, not by the gateway.
	if code, _ := post(t, srv, path, tokens["mallory"], mkBody(rv(), 0, "stage-a", "mallory")); code != http.StatusForbidden {
		t.Fatalf("mallory decision = %d, want 403", code)
	}
}

type portalDecisions struct{ U unstructured.Unstructured }

func (p *portalDecisions) decisions(stage string) []map[string]any {
	stages, _, _ := unstructured.NestedSlice(p.U.Object, "status", "approvalStages")
	for _, s := range stages {
		m := s.(map[string]any)
		if m["name"] == stage {
			var out []map[string]any
			for _, d := range m["decisions"].([]any) {
				out = append(out, d.(map[string]any))
			}
			return out
		}
	}
	return nil
}

func waitFor(t *testing.T, cond func() bool) {
	t.Helper()
	for i := 0; i < 100; i++ {
		if cond() {
			return
		}
		time.Sleep(100 * time.Millisecond)
	}
	t.Fatal("condition not met in 10s")
}
