package gateway

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestListKind(t *testing.T) {
	for k, want := range map[Kind]string{
		KindRequest:     "ResourceRequestList",
		KindProvisioned: "ProvisionedResourceList",
		KindCatalogue:   "ResourceCatalogueList",
	} {
		if got := k.ListKind(); got != want {
			t.Errorf("%s.ListKind() = %q, want %q", k, got, want)
		}
	}
}

func TestNameAndKindOf(t *testing.T) {
	o := Object{"kind": "ResourceRequest", "metadata": map[string]any{"name": "r1"}}
	if Name(o) != "r1" || KindOf(o) != KindRequest {
		t.Errorf("got name=%q kind=%q", Name(o), KindOf(o))
	}
	if Name(Object{}) != "" || KindOf(Object{}) != "" {
		t.Error("absent fields must give empty strings")
	}
}

func TestLoadCannedRequiresEveryKind(t *testing.T) {
	obj := map[Kind]string{
		KindCatalogue:   "apiVersion: portal.example.com/v1\nkind: ResourceCatalogue\nmetadata: {name: c}\n",
		KindRequest:     "apiVersion: portal.example.com/v1\nkind: ResourceRequest\nmetadata: {name: r}\n",
		KindProvisioned: "apiVersion: portal.example.com/v1\nkind: ProvisionedResource\nmetadata: {name: p}\n",
	}
	for _, missing := range Kinds {
		dir := t.TempDir()
		for k, y := range obj {
			if k == missing {
				continue
			}
			if err := os.WriteFile(filepath.Join(dir, string(k)+".yaml"), []byte(y), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		_, err := LoadCanned(dir)
		if err == nil || !strings.Contains(err.Error(), string(missing)) {
			t.Errorf("missing %s: err = %v", missing, err)
		}
	}
}
