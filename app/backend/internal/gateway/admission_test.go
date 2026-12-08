package gateway

// Tests for the ResourceRequest Status Policy (dev/policy/): a ValidatingAdmissionPolicy loaded into
// the envtest apiserver. Users are impersonated, so userInfo.username and userInfo.groups are real.

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	corev1 "k8s.io/api/core/v1"
	rbacv1 "k8s.io/api/rbac/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/kubernetes/scheme"
	"k8s.io/client-go/rest"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/yaml"
)

const (
	admNS          = "adm"
	controllerUser = "system:serviceaccount:portal-system:controller"
	writerGroup    = "status-writers" // RBAC only: may patch resourcerequests/status
	policyDir      = "../../../../dev/policy"
)

// Policy messages (dev/policy), one per rule.
const (
	msgSpec     = "spec is immutable"
	msgOwned    = "controller-owned"
	msgAppend   = "append-only"
	msgOne      = "exactly one decision"
	msgCaller   = "must be the authenticated user"
	msgSelf     = "cannot decide their own request"
	msgActive   = "active stage only"
	msgOnce     = "decides a stage once"
	msgEligible = "not eligible for this stage"
)

var admOnce sync.Once

// clientAs returns a client whose requests the apiserver attributes to user with groups.
func clientAs(t *testing.T, user string, groups ...string) client.Client {
	t.Helper()
	cfg := rest.CopyConfig(envCfg)
	cfg.Impersonate = rest.ImpersonationConfig{UserName: user, Groups: append([]string{writerGroup}, groups...)}
	c, err := client.New(cfg, client.Options{Scheme: scheme.Scheme})
	if err != nil {
		t.Fatal(err)
	}
	return c
}

// setupAdmission installs the policy files and the RBAC the impersonated users need.
func setupAdmission(t *testing.T) {
	t.Helper()
	requireEnv(t)
	admOnce.Do(func() {
		files, err := filepath.Glob(filepath.Join(policyDir, "*.yaml"))
		if err != nil || len(files) == 0 {
			t.Fatalf("no policy files in %s (err %v): tests would run without the policy", policyDir, err)
		}
		for _, f := range files {
			b, err := os.ReadFile(f)
			if err != nil {
				t.Fatal(err)
			}
			u := &unstructured.Unstructured{}
			if err := yaml.Unmarshal(b, &u.Object); err != nil {
				t.Fatal(err)
			}
			mustCreate(t, u)
		}
		mustCreate(t, &corev1.Namespace{ObjectMeta: metav1.ObjectMeta{Name: admNS}})
		mustCreate(t, &rbacv1.ClusterRole{
			ObjectMeta: metav1.ObjectMeta{Name: "adm-status-writer"},
			Rules:      []rbacv1.PolicyRule{{APIGroups: []string{"portal.example.com"}, Resources: []string{"resourcerequests", "resourcerequests/status", "provisionedresources/status"}, Verbs: []string{"patch", "update"}}},
		})
		mustCreate(t, &rbacv1.ClusterRoleBinding{
			ObjectMeta: metav1.ObjectMeta{Name: "adm-status-writer"},
			RoleRef:    rbacv1.RoleRef{APIGroup: "rbac.authorization.k8s.io", Kind: "ClusterRole", Name: "adm-status-writer"},
			Subjects:   []rbacv1.Subject{{APIGroup: "rbac.authorization.k8s.io", Kind: "Group", Name: writerGroup}},
		})
	})
}

type stage = map[string]any

func decision(approver, action string) map[string]any {
	return map[string]any{"approver": approver, "action": action, "timestamp": "2026-12-08T10:00:00Z"}
}

// newAdmRequest creates a request (spec resolved: stage-a = group approvers-a + user bob,
// stage-b = group approvers-b) and seeds its status as the controller.
func newAdmRequest(t *testing.T, name string, status []stage) {
	t.Helper()
	setupAdmission(t)
	o := newRequestObj(t, name)
	o["metadata"] = Object{"name": name, "namespace": admNS}
	u := &unstructured.Unstructured{Object: o}
	_ = unstructured.SetNestedSlice(u.Object, []any{
		stage{"name": "stage-a", "resolvedGroups": []any{"approvers-a"}, "resolvedUsers": []any{"bob"}, "requiredApprovals": int64(1)},
		stage{"name": "stage-b", "resolvedGroups": []any{"approvers-b"}, "requiredApprovals": int64(1)},
	}, "spec", "approvalStages")
	_ = unstructured.SetNestedField(u.Object, "alice", "spec", "requester")
	mustCreate(t, u)
	seed := make([]any, len(status))
	for i, s := range status {
		seed[i] = s
	}
	_ = unstructured.SetNestedSlice(u.Object, seed, "status", "approvalStages")
	_ = unstructured.SetNestedField(u.Object, "pending", "status", "phase")
	if err := clientAs(t, controllerUser).Status().Update(context.Background(), u); err != nil {
		t.Fatalf("controller seeding status of %s: %v", name, err)
	}
}

func activeStages(decisionsA ...any) []stage {
	a := stage{"name": "stage-a", "state": "active"}
	if len(decisionsA) > 0 {
		a["decisions"] = decisionsA
	}
	return []stage{a, {"name": "stage-b", "state": "pending"}}
}

// patchStatus merge-patches status.approvalStages (arrays replace whole) as c.
func patchStatus(c client.Client, name string, stages []stage, extra map[string]any) error {
	status := map[string]any{"approvalStages": stages}
	for k, v := range extra {
		status[k] = v
	}
	body, _ := json.Marshal(map[string]any{"status": status})
	u := &unstructured.Unstructured{}
	u.SetAPIVersion("portal.example.com/v1")
	u.SetKind("ResourceRequest")
	u.SetNamespace(admNS)
	u.SetName(name)
	return c.Status().Patch(context.Background(), u, client.RawPatch(types.MergePatchType, body))
}

// wantDenied wants an admission denial that carries the policy message for the rule under test.
func wantDenied(t *testing.T, err error, what, msg string) {
	t.Helper()
	if err == nil {
		t.Fatalf("%s: accepted, want denied", what)
	}
	if !apierrors.IsForbidden(err) {
		t.Fatalf("%s: %v, want 403 Forbidden (policy denial, distinct from the 422 of a stale resourceVersion)", what, err)
	}
	if !strings.Contains(err.Error(), msg) {
		t.Fatalf("%s: denied for another reason: %v, want %q", what, err, msg)
	}
}

// waitDenied retries until the freshly created policy binding is active, then returns the denial.
func waitDenied(t *testing.T, try func() error, what, msg string) {
	t.Helper()
	deadline := time.Now().Add(30 * time.Second)
	for {
		err := try()
		if err != nil {
			wantDenied(t, err, what, msg)
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("%s: still accepted after 30s, policy not enforced", what)
		}
		time.Sleep(300 * time.Millisecond)
	}
}

func TestStatusPolicyApproverMustBeCaller(t *testing.T) {
	newAdmRequest(t, "rr-forge", activeStages())

	// dana is eligible (group approvers-a) but writes bob's name.
	dana := clientAs(t, "dana", "approvers-a")
	waitDenied(t, func() error {
		return patchStatus(dana, "rr-forge", activeStages(decision("bob", "approve")), nil)
	}, "forged approver", msgCaller)

	if err := patchStatus(dana, "rr-forge", activeStages(decision("dana", "approve")), nil); err != nil {
		t.Fatalf("honest approver: %v", err)
	}
}

func TestStatusPolicyEligibility(t *testing.T) {
	newAdmRequest(t, "rr-elig", activeStages())
	// mallory is in no approver group and not in resolvedUsers: signs her own name, still denied.
	mallory := clientAs(t, "mallory")
	waitDenied(t, func() error {
		return patchStatus(mallory, "rr-elig", activeStages(decision("mallory", "approve")), nil)
	}, "non-approver", msgEligible)
	// approvers-b may not decide stage-a.
	wantDenied(t, patchStatus(clientAs(t, "ben", "approvers-b"), "rr-elig", activeStages(decision("ben", "approve")), nil), "wrong stage group", msgEligible)
	// bob is eligible by name (resolvedUsers), no group needed.
	if err := patchStatus(clientAs(t, "bob"), "rr-elig", activeStages(decision("bob", "approve")), nil); err != nil {
		t.Fatalf("approver by resolvedUsers: %v", err)
	}
}

func TestStatusPolicyRequesterCannotApprove(t *testing.T) {
	newAdmRequest(t, "rr-self", activeStages())
	// alice is the requester and also in the approver group.
	err := patchStatus(clientAs(t, "alice", "approvers-a"), "rr-self", activeStages(decision("alice", "approve")), nil)
	wantDenied(t, err, "requester approving own request", msgSelf)
}

func TestStatusPolicyAppendOnly(t *testing.T) {
	newAdmRequest(t, "rr-append", activeStages(decision("dana", "approve")))
	erin := clientAs(t, "erin", "approvers-a")
	wantDenied(t, patchStatus(erin, "rr-append", activeStages(decision("dana", "reject"), decision("erin", "approve")), nil), "rewritten old decision", msgAppend)
	wantDenied(t, patchStatus(erin, "rr-append", activeStages(), nil), "dropped old decision", msgAppend)
	wantDenied(t, patchStatus(erin, "rr-append", activeStages(decision("dana", "approve"), decision("erin", "approve"), decision("erin", "approve")), nil), "two decisions at once", msgOne)
	if err := patchStatus(erin, "rr-append", activeStages(decision("dana", "approve"), decision("erin", "approve")), nil); err != nil {
		t.Fatalf("honest append after an existing decision: %v", err)
	}
}

func TestStatusPolicyControllerFieldsFrozen(t *testing.T) {
	newAdmRequest(t, "rr-frozen", activeStages())
	dana := clientAs(t, "dana", "approvers-a")
	ok := decision("dana", "approve")
	withState := activeStages(ok)
	withState[0]["state"] = "completed"
	wantDenied(t, patchStatus(dana, "rr-frozen", withState, nil), "changed stage state", msgOwned)
	wantDenied(t, patchStatus(dana, "rr-frozen", activeStages(ok), map[string]any{"phase": "approved"}), "changed phase", msgOwned)
	wantDenied(t, patchStatus(dana, "rr-frozen", activeStages(ok), map[string]any{"notificationSent": true}), "changed notificationSent", msgOwned)
	wantDenied(t, patchStatus(dana, "rr-frozen", activeStages(ok), map[string]any{"failureReason": "x"}), "changed failureReason", msgOwned)
}

func TestStatusPolicyStageAndDuplicate(t *testing.T) {
	newAdmRequest(t, "rr-stage", activeStages(decision("dana", "approve")))
	// stage-b is pending in the old object.
	pend := activeStages(decision("dana", "approve"))
	pend[1]["decisions"] = []any{decision("ben", "approve")}
	wantDenied(t, patchStatus(clientAs(t, "ben", "approvers-b"), "rr-stage", pend, nil), "decision on a non-active stage", msgActive)
	// dana decides stage-a a second time.
	wantDenied(t, patchStatus(clientAs(t, "dana", "approvers-a"), "rr-stage", activeStages(decision("dana", "approve"), decision("dana", "approve")), nil), "second decision by the same user", msgOnce)
}

func TestStatusPolicySpecAndController(t *testing.T) {
	newAdmRequest(t, "rr-spec", activeStages())
	ctx := context.Background()
	// A user who may update the main resource still cannot change spec.
	u := &unstructured.Unstructured{}
	u.SetAPIVersion("portal.example.com/v1")
	u.SetKind("ResourceRequest")
	if err := adminC.Get(ctx, client.ObjectKey{Namespace: admNS, Name: "rr-spec"}, u); err != nil {
		t.Fatal(err)
	}
	_ = unstructured.SetNestedField(u.Object, int64(7), "spec", "previousGeneration")
	wantDenied(t, clientAs(t, "dana", "approvers-a").Update(ctx, u), "changed spec", msgSpec)

	// The controller keeps full control of phase and state.
	ctrl := clientAs(t, controllerUser)
	done := activeStages(decision("dana", "approve"))
	done[0]["state"] = "completed"
	if err := patchStatus(ctrl, "rr-spec", done, map[string]any{"phase": "approved"}); err != nil {
		t.Fatalf("controller changing phase/state: %v", err)
	}
}
