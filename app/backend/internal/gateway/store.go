// Package gateway is the HTTP/JSON + SSE front the Phoenix portal talks to (ADR 0001).
// It returns raw Kubernetes object JSON; shapes are the CRD shapes, not a second schema.
package gateway

import (
	"context"

	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
)

// Kind is the Kubernetes kind of an object the gateway serves.
type Kind string

const (
	KindRequest     Kind = "ResourceRequest"
	KindProvisioned Kind = "ProvisionedResource"
	KindCatalogue   Kind = "ResourceCatalogue"
)

// Kinds lists every kind the gateway serves, in replay order.
var Kinds = []Kind{KindCatalogue, KindRequest, KindProvisioned}

// ListKind is the Kubernetes kind of the list wrapper for k, e.g. ResourceRequestList.
func (k Kind) ListKind() string { return string(k) + "List" }

// Object is a raw Kubernetes object (decoded JSON), passed through unchanged.
type Object = map[string]any

// EventType is the change type on the /events stream.
type EventType string

const (
	EventAdded    EventType = "ADDED"
	EventModified EventType = "MODIFIED"
	EventDeleted  EventType = "DELETED"
)

// Event is one change on the /events stream.
type Event struct {
	Type   EventType
	Kind   Kind
	Object Object
}

// Store is where the gateway reads from. Step 1 is Canned (fixtures); step 2 is the informer cache.
type Store interface {
	// List returns every object of the kind, sorted by name.
	List(kind Kind) []Object
	// Get returns the object with the given metadata.name.
	Get(kind Kind, name string) (Object, bool)
	// Watch sends the current objects as ADDED, then live changes, until ctx is done.
	Watch(ctx context.Context) <-chan Event
}

// Name returns metadata.name of a raw object ("" if absent).
func Name(o Object) string {
	n, _, _ := unstructured.NestedString(o, "metadata", "name")
	return n
}

// KindOf returns the object's kind ("" if absent).
func KindOf(o Object) Kind {
	k, _, _ := unstructured.NestedString(o, "kind")
	return Kind(k)
}
