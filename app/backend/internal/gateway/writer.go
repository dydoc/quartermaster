package gateway

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/client-go/dynamic"
	"k8s.io/client-go/rest"

	portalv1 "github.com/dydoc/quartermaster/app/backend/api/v1"
)

// ErrUserToken means the user's token is missing, malformed or expired: the portal sends them to login.
var ErrUserToken = errors.New("gateway: user token missing, malformed or expired")

// APIError is a failure the gateway itself reports, as opposed to one the Kubernetes API returned.
type APIError struct {
	Status int
	Code   string
}

func (e *APIError) Error() string { return fmt.Sprintf("%d %s", e.Status, e.Code) }

// DecisionInput is one approval decision. Approver is stamped by the gateway from the user token.
type DecisionInput struct {
	Stage    string
	Action   portalv1.DecisionAction
	Approver string
}

// Writer performs the writes. Every call acts with the caller's own token and nothing else.
type Writer interface {
	CreateRequest(ctx context.Context, userToken string, obj Object) (Object, error)
	AppendDecision(ctx context.Context, userToken, name string, d DecisionInput) (Object, error)
}

// K8sWriter writes to the Kubernetes API as the logged-in user.
type K8sWriter struct {
	anon  *rest.Config // host + TLS trust only; no credentials, so a missing token can never fall back to the gateway's
	store Store        // where the current request (namespace, resourceVersion, stages) is read from
	now   func() time.Time
}

var _ Writer = (*K8sWriter)(nil)

// NewK8sWriter derives a credential-free config from base (host, CA) and refuses insecure TLS.
func NewK8sWriter(base *rest.Config, store Store) (*K8sWriter, error) {
	if base.Insecure {
		return nil, errors.New("gateway: refusing to talk to the Kubernetes API without verifying TLS")
	}
	return &K8sWriter{anon: rest.AnonymousClientConfig(base), store: store, now: time.Now}, nil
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

const patchAttempts = 4

// AppendDecision appends d to status.approvalStages[stage].decisions with a JSON patch that first
// tests metadata.resourceVersion, so a concurrent change fails the patch instead of being
// clobbered. The request is read from the cache (users hold no read verbs); a stale cache just
// fails the test and is retried.
func (w *K8sWriter) AppendDecision(ctx context.Context, userToken, name string, d DecisionInput) (Object, error) {
	dc, err := w.client(userToken)
	if err != nil {
		return nil, err
	}
	var lastErr error
	for attempt := 0; attempt < patchAttempts; attempt++ {
		if attempt > 0 {
			select {
			case <-time.After(time.Duration(attempt) * 150 * time.Millisecond):
			case <-ctx.Done():
				return nil, ctx.Err()
			}
		}
		cur, ok := w.store.Get(KindRequest, name)
		if !ok {
			return nil, &APIError{Status: 404, Code: "not_found"}
		}
		u := &unstructured.Unstructured{Object: cur}
		patch, err := decisionPatch(u, d, w.now())
		if err != nil {
			return nil, err
		}
		out, err := dc.Resource(Resources[KindRequest]).Namespace(u.GetNamespace()).
			Patch(ctx, name, types.JSONPatchType, patch, metav1.PatchOptions{}, "status")
		if err == nil {
			return out.Object, nil
		}
		if !isPatchConflict(err) {
			return nil, err
		}
		lastErr = err
	}
	return nil, lastErr
}

// decisionPatch builds the RFC 6902 patch for cur: test resourceVersion, then append.
func decisionPatch(cur *unstructured.Unstructured, d DecisionInput, now time.Time) ([]byte, error) {
	stages, _, _ := unstructured.NestedSlice(cur.Object, "status", "approvalStages")
	idx := -1
	var existing []any
	for i, s := range stages {
		m, _ := s.(map[string]any)
		if n, _ := m["name"].(string); n == d.Stage {
			idx = i
			existing, _ = m["decisions"].([]any)
			break
		}
	}
	if idx < 0 {
		return nil, &APIError{Status: 422, Code: "stage_not_found"}
	}
	decision := map[string]any{
		"approver":  d.Approver,
		"timestamp": now.UTC().Format(time.RFC3339),
		"action":    string(d.Action),
	}
	base := fmt.Sprintf("/status/approvalStages/%d/decisions", idx)
	add := map[string]any{"op": "add", "path": base + "/-", "value": decision}
	if existing == nil {
		add = map[string]any{"op": "add", "path": base, "value": []any{decision}}
	}
	return json.Marshal([]any{
		map[string]any{"op": "test", "path": "/metadata/resourceVersion", "value": cur.GetResourceVersion()},
		add,
	})
}

// isPatchConflict reports a possibly lost race, worth a retry against a fresher cache: 409, or the
// bare 422 the API server answers when a JSON patch "test" operation fails (it carries no detail
// to tell it from other 422s). A real 422 just repeats and is returned after the last attempt.
func isPatchConflict(err error) bool {
	var se *apierrors.StatusError
	return errors.As(err, &se) && (se.Status().Code == 409 || se.Status().Code == 422)
}

// UserFromToken reads the username (preferred_username, which the dev cluster also uses as the k8s
// username) from the JWT payload WITHOUT verifying the signature. That is safe only because the
// same token is then used for the write and the API server verifies it: a forged token makes the
// write fail. Never use this result for anything that happens before or without that write.
func UserFromToken(token string, now time.Time) (string, error) {
	parts := strings.Split(strings.TrimSpace(token), ".")
	if len(parts) != 3 {
		return "", ErrUserToken
	}
	raw, err := base64.RawURLEncoding.DecodeString(strings.TrimRight(parts[1], "="))
	if err != nil {
		return "", ErrUserToken
	}
	var claims struct {
		Username string   `json:"preferred_username"`
		Exp      *float64 `json:"exp"`
	}
	if err := json.Unmarshal(raw, &claims); err != nil || claims.Username == "" {
		return "", ErrUserToken
	}
	if claims.Exp != nil && now.Unix() >= int64(*claims.Exp) {
		return "", ErrUserToken
	}
	return claims.Username, nil
}
