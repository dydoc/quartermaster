package gateway

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"sync"
	"time"

	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/client-go/dynamic"
	"k8s.io/client-go/dynamic/dynamicinformer"
	"k8s.io/client-go/rest"
	"k8s.io/client-go/tools/cache"

	portalv1 "github.com/dydoc/quartermaster/app/backend/api/v1"
)

// watchBuffer is how many live events a /events subscriber may lag behind before it is dropped.
// A dropped subscriber's channel closes, the SSE handler returns, and the portal reconnects and
// gets a fresh replay.
const watchBuffer = 256

// Resources maps each served kind to its REST resource.
var Resources = map[Kind]schema.GroupVersionResource{
	KindRequest:     portalv1.GroupVersion.WithResource("resourcerequests"),
	KindProvisioned: portalv1.GroupVersion.WithResource("provisionedresources"),
	KindCatalogue:   portalv1.GroupVersion.WithResource("resourcecatalogues"),
}

// Informer is the live Store: one list+watch per kind, run with the gateway's own credentials.
// It sees every object; per-user filtering is the portal's job (ADR 0001).
type Informer struct {
	informers map[Kind]cache.SharedIndexInformer

	mu   sync.Mutex // guards subs and orders publish vs. snapshot
	subs map[*subscriber]struct{}
}

var _ Store = (*Informer)(nil)

type subscriber struct{ ch chan Event }

// NewInformer starts the informers with cfg and blocks until their caches are synced or ctx is done.
func NewInformer(ctx context.Context, cfg *rest.Config, resync time.Duration) (*Informer, error) {
	if cfg.Insecure {
		return nil, errors.New("gateway: refusing to talk to the Kubernetes API without verifying TLS")
	}
	dc, err := dynamic.NewForConfig(cfg)
	if err != nil {
		return nil, err
	}
	f := dynamicinformer.NewDynamicSharedInformerFactory(dc, resync)
	in := &Informer{informers: map[Kind]cache.SharedIndexInformer{}, subs: map[*subscriber]struct{}{}}
	for _, k := range Kinds {
		inf := f.ForResource(Resources[k]).Informer()
		if _, err := inf.AddEventHandler(in.handler(k)); err != nil {
			return nil, err
		}
		in.informers[k] = inf
	}
	f.Start(ctx.Done())
	for k, ok := range f.WaitForCacheSync(ctx.Done()) {
		if !ok {
			return nil, fmt.Errorf("informer cache for %s did not sync", k.Resource)
		}
	}
	return in, nil
}

func (in *Informer) handler(kind Kind) cache.ResourceEventHandler {
	return cache.ResourceEventHandlerFuncs{
		AddFunc: func(o any) { in.publish(EventAdded, kind, o) },
		UpdateFunc: func(old, o any) {
			// A periodic resync replays unchanged objects; only real changes are events.
			if ou, ok := old.(*unstructured.Unstructured); ok {
				if nu, ok := o.(*unstructured.Unstructured); ok && ou.GetResourceVersion() == nu.GetResourceVersion() {
					return
				}
			}
			in.publish(EventModified, kind, o)
		},
		DeleteFunc: func(o any) {
			if t, ok := o.(cache.DeletedFinalStateUnknown); ok {
				o = t.Obj
			}
			in.publish(EventDeleted, kind, o)
		},
	}
}

func (in *Informer) publish(t EventType, kind Kind, o any) {
	u, ok := o.(*unstructured.Unstructured)
	if !ok {
		return
	}
	ev := Event{Type: t, Kind: kind, Object: u.Object}
	in.mu.Lock()
	defer in.mu.Unlock()
	for s := range in.subs {
		select {
		case s.ch <- ev:
		default: // too slow: drop it, it reconnects and replays
			delete(in.subs, s)
			close(s.ch)
		}
	}
}

func (in *Informer) objects(kind Kind) []Object {
	items := in.informers[kind].GetStore().List()
	out := make([]Object, 0, len(items))
	for _, it := range items {
		if u, ok := it.(*unstructured.Unstructured); ok {
			out = append(out, u.Object)
		}
	}
	sort.Slice(out, func(i, j int) bool { return Name(out[i]) < Name(out[j]) })
	return out
}

func (in *Informer) List(kind Kind) []Object { return in.objects(kind) }

func (in *Informer) Get(kind Kind, name string) (Object, bool) {
	for _, it := range in.informers[kind].GetStore().List() {
		if u, ok := it.(*unstructured.Unstructured); ok && u.GetName() == name {
			return u.Object, true
		}
	}
	return nil, false
}

// Watch replays the cache as ADDED, then streams live changes until ctx is done. The snapshot and
// the subscription are taken together under the lock, so no change is lost between them; an object
// may arrive twice (ADDED in the replay, then its own event), which is harmless to the portal.
func (in *Informer) Watch(ctx context.Context) <-chan Event {
	out := make(chan Event)
	s := &subscriber{ch: make(chan Event, watchBuffer)}

	in.mu.Lock()
	var replay []Event
	for _, k := range Kinds {
		for _, o := range in.objects(k) {
			replay = append(replay, Event{Type: EventAdded, Kind: k, Object: o})
		}
	}
	in.subs[s] = struct{}{}
	in.mu.Unlock()

	go func() {
		defer close(out)
		defer func() {
			in.mu.Lock()
			if _, ok := in.subs[s]; ok {
				delete(in.subs, s)
				close(s.ch)
			}
			in.mu.Unlock()
		}()
		send := func(ev Event) bool {
			select {
			case out <- ev:
				return true
			case <-ctx.Done():
				return false
			}
		}
		for _, ev := range replay {
			if !send(ev) {
				return
			}
		}
		for {
			select {
			case <-ctx.Done():
				return
			case ev, ok := <-s.ch:
				if !ok || !send(ev) {
					return
				}
			}
		}
	}()
	return out
}
