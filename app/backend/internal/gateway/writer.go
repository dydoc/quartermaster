package gateway

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/dynamic"
	"k8s.io/client-go/rest"
)

// ErrUserToken means the user's token is missing, malformed or expired: the portal sends them to login.
var ErrUserToken = errors.New("gateway: user token missing, malformed or expired")

// APIError is a failure the gateway itself reports, as opposed to one the Kubernetes API returned.
type APIError struct {
	Status int
	Code   string
}

func (e *APIError) Error() string { return fmt.Sprintf("%d %s", e.Status, e.Code) }

// DecisionsPatch replaces one stage's decisions list. Decisions is the full new list (old entries
// plus the caller's), supplied by the portal and passed through untouched: the cluster's
// admission policy, not the gateway, enforces append-only and approver identity.
type DecisionsPatch struct {
	Namespace, Name, ResourceVersion string
	StageIndex                       int
	Stage                            string
	Decisions                        []json.RawMessage
}

// Writer performs the writes. Every call acts with the caller's own token and nothing else.
type Writer interface {
	CreateRequest(ctx context.Context, userToken string, obj Object) (Object, error)
	PatchDecisions(ctx context.Context, userToken string, p DecisionsPatch) (Object, error)
}

// K8sWriter writes to the Kubernetes API as the logged-in user.
type K8sWriter struct {
	anon *rest.Config // host + TLS trust only; no credentials, so a missing token can never fall back to the gateway's
}

var _ Writer = (*K8sWriter)(nil)

// NewK8sWriter derives a credential-free config from base (host, CA) and refuses insecure TLS.
func NewK8sWriter(base *rest.Config) (*K8sWriter, error) {
	if base.Insecure {
		return nil, errors.New("gateway: refusing to talk to the Kubernetes API without verifying TLS")
	}
	return &K8sWriter{anon: rest.AnonymousClientConfig(base)}, nil
}

func (w *K8sWriter) client(userToken string) (dynamic.Interface, error) {
	if strings.TrimSpace(userToken) == "" {
		return nil, ErrUserToken
	}
	cfg := rest.CopyConfig(w.anon)
	cfg.BearerToken = userToken
	return dynamic.NewForConfig(cfg)
}

func (w *K8sWriter) CreateRequest(ctx context.Context, userToken string, obj Object) (Object, error) {
	dc, err := w.client(userToken)
	if err != nil {
		return nil, err
	}
	u := &unstructured.Unstructured{Object: obj}
	out, err := dc.Resource(Resources[KindRequest]).Namespace(u.GetNamespace()).Create(ctx, u, metav1.CreateOptions{})
	if err != nil {
		return nil, err
	}
	return out.Object, nil
}

// PatchDecisions replaces one stage's decisions with a JSON patch on the status subresource, as the
// user. The two tests make a concurrent change (stale resourceVersion) or a reordered stage fail
// the patch instead of being clobbered; `add` creates the field when absent. A failure is returned
// as-is: no retry, the portal re-reads and decides again.
func (w *K8sWriter) PatchDecisions(ctx context.Context, userToken string, p DecisionsPatch) (Object, error) {
	dc, err := w.client(userToken)
	if err != nil {
		return nil, err
	}
	stage := fmt.Sprintf("/status/approvalStages/%d", p.StageIndex)
	patch, err := json.Marshal([]map[string]any{
		{"op": "test", "path": "/metadata/resourceVersion", "value": p.ResourceVersion},
		{"op": "test", "path": stage + "/name", "value": p.Stage},
		{"op": "add", "path": stage + "/decisions", "value": p.Decisions},
	})
	if err != nil {
		return nil, err
	}
	out, err := dc.Resource(Resources[KindRequest]).Namespace(p.Namespace).
		Patch(ctx, p.Name, types.JSONPatchType, patch, metav1.PatchOptions{}, "status")
	if err != nil {
		return nil, err
	}
	return out.Object, nil
}
