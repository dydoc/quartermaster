package gateway

import (
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"strings"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"

	portalv1 "github.com/dydoc/quartermaster/app/backend/api/v1"
)

const maxBody = 1 << 20

// userToken returns the forwarded user token, or answers 401 {"error":"user_token"} and false.
func (s *server) userToken(w http.ResponseWriter, r *http.Request) (string, bool) {
	t := strings.TrimSpace(r.Header.Get("X-User-Token"))
	if t == "" {
		writeError(w, http.StatusUnauthorized, "user_token")
		return "", false
	}
	return t, true
}

// decodeBody reads a JSON object body, answering 400 on anything else.
func decodeBody(w http.ResponseWriter, r *http.Request, into any) bool {
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxBody))
	if err := dec.Decode(into); err != nil {
		writeError(w, http.StatusBadRequest, "invalid_body")
		return false
	}
	return true
}

// POST /requests: the portal sends the full ResourceRequest; the gateway only checks it is one, and
// that it names a namespace, then creates it as the user.
func (s *server) createRequest(w http.ResponseWriter, r *http.Request) {
	token, ok := s.userToken(w, r)
	if !ok {
		return
	}
	if s.writer == nil {
		writeError(w, http.StatusNotImplemented, "not_implemented")
		return
	}
	var obj Object
	if !decodeBody(w, r, &obj) {
		return
	}
	u := &unstructured.Unstructured{Object: obj}
	switch {
	case u.GetAPIVersion() != portalv1.GroupVersion.String() || KindOf(obj) != KindRequest:
		writeError(w, http.StatusBadRequest, "invalid_kind")
		return
	case u.GetNamespace() == "":
		writeError(w, http.StatusBadRequest, "namespace_required")
		return
	}
	out, err := s.writer.CreateRequest(r.Context(), token, obj)
	if err != nil {
		writeFailure(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, out)
}

// POST /requests/{name}/decisions: the portal sends the namespace, the resourceVersion it read, the
// stage and the stage's full new decisions list. The gateway only checks the envelope and forwards
// it as the user; it stamps nothing and decodes no token.
func (s *server) replaceDecisions(w http.ResponseWriter, r *http.Request) {
	token, ok := s.userToken(w, r)
	if !ok {
		return
	}
	if s.writer == nil {
		writeError(w, http.StatusNotImplemented, "not_implemented")
		return
	}
	var body struct {
		Namespace       string            `json:"namespace"`
		ResourceVersion string            `json:"resourceVersion"`
		StageIndex      *int              `json:"stageIndex"`
		Stage           string            `json:"stage"`
		Decisions       []json.RawMessage `json:"decisions"`
	}
	if !decodeBody(w, r, &body) {
		return
	}
	switch {
	case body.Namespace == "":
		writeError(w, http.StatusBadRequest, "namespace_required")
		return
	case body.ResourceVersion == "", body.Stage == "", body.StageIndex == nil, *body.StageIndex < 0, len(body.Decisions) == 0:
		writeError(w, http.StatusBadRequest, "invalid_decision")
		return
	}
	out, err := s.writer.PatchDecisions(r.Context(), token, DecisionsPatch{
		Namespace: body.Namespace, Name: r.PathValue("name"), ResourceVersion: body.ResourceVersion,
		StageIndex: *body.StageIndex, Stage: body.Stage, Decisions: body.Decisions,
	})
	if err != nil {
		writeFailure(w, err)
		return
	}
	writeJSON(w, http.StatusOK, out)
}

// writeFailure maps a write error to the wire contract. A 401 from Kubernetes means the user's
// token was rejected or expired, which the portal answers with a re-login.
func writeFailure(w http.ResponseWriter, err error) {
	var api *APIError
	var se *apierrors.StatusError
	switch {
	case errors.Is(err, ErrUserToken):
		writeError(w, http.StatusUnauthorized, "user_token")
	case errors.As(err, &api):
		writeError(w, api.Status, api.Code)
	case errors.As(err, &se):
		st := se.Status()
		if st.Code == http.StatusUnauthorized {
			writeError(w, http.StatusUnauthorized, "user_token")
			return
		}
		code := int(st.Code)
		if code < 400 || code > 599 {
			code = http.StatusBadGateway
		}
		body := Object{"error": strings.ToLower(string(st.Reason))}
		if code < 500 { // client errors (admission denials, conflicts) help the user; 5xx detail stays in the cluster
			body["message"] = st.Message
		}
		writeJSON(w, code, body)
	default:
		log.Printf("write failed: %v", err) // errors carry no tokens: they come from the API client
		writeError(w, http.StatusBadGateway, "upstream")
	}
}
