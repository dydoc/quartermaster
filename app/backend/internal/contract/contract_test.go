// Package contract verifies the CRD contract against a real kube-apiserver
// (envtest): fixtures are admitted, and the CEL rules reject what they must.
// Needs KUBEBUILDER_ASSETS (kube-apiserver + etcd); skipped when unset.
package contract

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/client-go/kubernetes/scheme"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/envtest"
	"sigs.k8s.io/yaml"
)

var c client.Client

// skipReason is set when envtest assets are missing; every test then skips visibly.
var skipReason string

var (
	devDir      = filepath.Join("..", "..", "..", "..", "dev")
	fixturesDir = filepath.Join(devDir, "fixtures")
)

func TestMain(m *testing.M) {
	if os.Getenv("KUBEBUILDER_ASSETS") == "" {
		skipReason = "KUBEBUILDER_ASSETS unset (make test sets it)"
		os.Exit(m.Run())
	}
	env := &envtest.Environment{
		CRDDirectoryPaths:     []string{filepath.Join(devDir, "crds")},
		ErrorIfCRDPathMissing: true,
	}
	cfg, err := env.Start()
	if err != nil {
		panic(err)
	}
	c, err = client.New(cfg, client.Options{Scheme: scheme.Scheme})
	if err != nil {
		panic(err)
	}
	code := m.Run()
	_ = env.Stop()
	os.Exit(code)
}

func load(t *testing.T, rel string) *unstructured.Unstructured {
	t.Helper()
	if skipReason != "" {
		t.Skip(skipReason)
	}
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

// createWithStatus creates the object and then writes its status via the subresource,
// as the controller would.
func createWithStatus(t *testing.T, u *unstructured.Unstructured) error {
	t.Helper()
	status, hasStatus, err := unstructured.NestedMap(u.Object, "status")
	if err != nil {
		t.Fatal(err)
	}
	if err := c.Create(context.Background(), u); err != nil {
		return err
	}
	if hasStatus {
		if err := unstructured.SetNestedMap(u.Object, status, "status"); err != nil {
			t.Fatal(err)
		}
		return c.Status().Update(context.Background(), u)
	}
	return nil
}

func ensureNamespace(t *testing.T) {
	t.Helper()
	if err := c.Create(context.Background(), load(t, "00-namespace.yaml")); err != nil && !apierrors.IsAlreadyExists(err) {
		t.Fatal(err)
	}
}

// mutateStages edits the catalogue/request approval stages in place.
func mutateStages(u *unstructured.Unstructured, f func(stages []any)) {
	stages, _, _ := unstructured.NestedSlice(u.Object, "spec", "approvalPolicy", "stages")
	f(stages)
	_ = unstructured.SetNestedSlice(u.Object, stages, "spec", "approvalPolicy", "stages")
}

// newRequest creates a fresh pending request named name and returns it.
func newRequest(t *testing.T, name string) *unstructured.Unstructured {
	t.Helper()
	ensureNamespace(t)
	u := load(t, "requests/rr-pending.yaml")
	u.SetName(name)
	if err := createWithStatus(t, u); err != nil {
		t.Fatal(err)
	}
	return u
}

func TestFixturesAreAdmitted(t *testing.T) {
	ensureNamespace(t)
	files, err := filepath.Glob(filepath.Join(fixturesDir, "*.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	reqs, err := filepath.Glob(filepath.Join(fixturesDir, "requests", "*.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	for _, f := range append(files, reqs...) {
		rel, _ := filepath.Rel(fixturesDir, f)
		if rel == "00-namespace.yaml" {
			continue
		}
		t.Run(rel, func(t *testing.T) {
			u := load(t, rel)
			if err := createWithStatus(t, u); err != nil {
				t.Fatalf("fixture rejected: %v", err)
			}
		})
	}
}

func rejected(t *testing.T, err error, want string) {
	t.Helper()
	if err == nil {
		t.Fatalf("expected rejection containing %q, got success", want)
	}
	if !strings.Contains(err.Error(), want) {
		t.Fatalf("expected error containing %q, got: %v", want, err)
	}
}

func TestRequestImmutableGovernanceFields(t *testing.T) {
	u := newRequest(t, "rr-immutable")
	cases := map[string]struct {
		path []string
		val  any
		want string
	}{
		"action":         {[]string{"spec", "action"}, "delete", "action is immutable"},
		"requester":      {[]string{"spec", "requester"}, "mallory@example.test", "requester is immutable"},
		"approvalStages": {[]string{"spec", "approvalStages"}, []any{map[string]any{"name": "x", "requiredApprovals": int64(1)}}, "approvalStages is immutable"},
		"resourceType":   {[]string{"spec", "resourceType"}, "other", "resourceType is immutable"},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			cur := &unstructured.Unstructured{}
			cur.SetGroupVersionKind(u.GroupVersionKind())
			if err := c.Get(context.Background(), client.ObjectKeyFromObject(u), cur); err != nil {
				t.Fatal(err)
			}
			if err := unstructured.SetNestedField(cur.Object, tc.val, tc.path...); err != nil {
				t.Fatal(err)
			}
			rejected(t, c.Update(context.Background(), cur), tc.want)
		})
	}
}

func TestRequestStatusPhaseEnum(t *testing.T) {
	u := newRequest(t, "rr-bad-phase")
	if err := unstructured.SetNestedField(u.Object, "bogus", "status", "phase"); err != nil {
		t.Fatal(err)
	}
	rejected(t, c.Status().Update(context.Background(), u), "phase")
}

func TestRequestUpdateNeedsTargetRef(t *testing.T) {
	ensureNamespace(t)
	u := load(t, "requests/rr-pending.yaml")
	u.SetName("rr-update-no-target")
	delete(u.Object, "status")
	if err := unstructured.SetNestedField(u.Object, "update", "spec", "action"); err != nil {
		t.Fatal(err)
	}
	rejected(t, c.Create(context.Background(), u), "targetRef is required")
}

func TestCatalogueConstraints(t *testing.T) {
	cases := map[string]struct {
		mutate func(u *unstructured.Unstructured)
		want   string
	}{
		"prefix too long": {func(u *unstructured.Unstructured) {
			_ = unstructured.SetNestedField(u.Object, strings.Repeat("p", 28), "spec", "targetCRD", "instanceNamePrefix")
		}, "63-char"},
		"requiredApprovals zero": {func(u *unstructured.Unstructured) {
			mutateStages(u, func(s []any) { s[0].(map[string]any)["requiredApprovals"] = int64(0) })
		}, "requiredApprovals"},
		"bad stage name": {func(u *unstructured.Unstructured) {
			mutateStages(u, func(s []any) { s[0].(map[string]any)["name"] = "Stage_A" })
		}, "name"},
		"duplicate stage names": {func(u *unstructured.Unstructured) {
			mutateStages(u, func(s []any) { s[1].(map[string]any)["name"] = "stage-a" })
		}, "stage names must be unique"},
		"groups without groupsClaim": {func(u *unstructured.Unstructured) {
			unstructured.RemoveNestedField(u.Object, "spec", "approvalPolicy", "groupsClaim")
		}, "groupsClaim is required"},
		"idpGroup without values": {func(u *unstructured.Unstructured) {
			mutateStages(u, func(s []any) { s[0].(map[string]any)["approvers"] = []any{map[string]any{"type": "idpGroup"}} })
		}, "values is required"},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			u := load(t, "10-catalogue.yaml")
			u.SetName("bad-" + strings.ReplaceAll(name, " ", "-"))
			tc.mutate(u)
			rejected(t, c.Create(context.Background(), u), tc.want)
		})
	}
}

func TestDemoResourceCRD(t *testing.T) {
	ensureNamespace(t)
	u := &unstructured.Unstructured{Object: map[string]any{
		"apiVersion": "demo.portal.example.com/v1",
		"kind":       "DemoResource",
		"metadata":   map[string]any{"name": "demo-x", "namespace": "portal"},
		"spec":       map[string]any{"message": "hi"},
	}}
	if err := c.Create(context.Background(), u); err != nil {
		t.Fatal(err)
	}
	u.Object["status"] = map[string]any{"conditions": []any{map[string]any{
		"type": "Ready", "status": "True", "reason": "Ready", "message": "ok",
		"lastTransitionTime": "2026-12-03T10:00:00Z",
	}}}
	if err := c.Status().Update(context.Background(), u); err != nil {
		t.Fatal(err)
	}
}
