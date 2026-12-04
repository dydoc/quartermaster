package gateway

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"

	utilyaml "k8s.io/apimachinery/pkg/util/yaml"
)

// Canned serves the objects in a fixtures directory (dev/fixtures). Read-only.
type Canned struct {
	objects map[Kind][]Object
}

var _ Store = (*Canned)(nil)

// LoadCanned reads every *.yaml/*.yml under dir (recursively) and keeps the portal kinds.
func LoadCanned(dir string) (*Canned, error) {
	c := &Canned{objects: map[Kind][]Object{}}
	err := filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() || !(strings.HasSuffix(path, ".yaml") || strings.HasSuffix(path, ".yml")) {
			return nil
		}
		f, err := os.Open(path)
		if err != nil {
			return err
		}
		defer f.Close()
		dec := utilyaml.NewYAMLOrJSONDecoder(f, 4096)
		for {
			var obj Object
			if err := dec.Decode(&obj); errors.Is(err, io.EOF) {
				return nil
			} else if err != nil {
				return fmt.Errorf("%s: %w", path, err)
			}
			kind, _ := obj["kind"].(string)
			switch k := Kind(kind); k {
			case KindRequest, KindProvisioned, KindCatalogue:
				c.objects[k] = append(c.objects[k], obj)
			}
		}
	})
	if err != nil {
		return nil, err
	}
	if len(c.objects) == 0 {
		return nil, fmt.Errorf("no portal objects found under %s", dir)
	}
	for _, list := range c.objects {
		sort.Slice(list, func(i, j int) bool { return Name(list[i]) < Name(list[j]) })
	}
	return c, nil
}

func (c *Canned) List(kind Kind) []Object { return c.objects[kind] }

func (c *Canned) Get(kind Kind, name string) (Object, bool) {
	for _, o := range c.objects[kind] {
		if Name(o) == name {
			return o, true
		}
	}
	return nil, false
}

// Watch replays the fixtures as ADDED and then stays quiet: canned data never changes.
func (c *Canned) Watch(ctx context.Context) <-chan Event {
	ch := make(chan Event)
	go func() {
		defer close(ch)
		for _, kind := range []Kind{KindCatalogue, KindRequest, KindProvisioned} {
			for _, o := range c.objects[kind] {
				select {
				case ch <- Event{Type: EventAdded, Kind: kind, Object: o}:
				case <-ctx.Done():
					return
				}
			}
		}
		<-ctx.Done()
	}()
	return ch
}

// Name returns metadata.name of a raw object ("" if absent).
func Name(o Object) string {
	md, _ := o["metadata"].(map[string]any)
	n, _ := md["name"].(string)
	return n
}
