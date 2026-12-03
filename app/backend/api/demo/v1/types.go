// Package v1 holds the stub DemoResource target CRD used for the hackweek demo.
// +kubebuilder:object:generate=true
// +groupName=demo.portal.example.com
package v1

import (
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"sigs.k8s.io/controller-runtime/pkg/scheme"
)

var (
	GroupVersion  = schema.GroupVersion{Group: "demo.portal.example.com", Version: "v1"}
	SchemeBuilder = &scheme.Builder{GroupVersion: GroupVersion}
	AddToScheme   = SchemeBuilder.AddToScheme
)

// DemoResourceSpec is the user-facing configuration.
type DemoResourceSpec struct {
	// +kubebuilder:validation:MinLength=1
	Message string `json:"message"`
}

// DemoResourceStatus carries the Ready condition set by the demo-target controller.
type DemoResourceStatus struct {
	// +listType=map
	// +listMapKey=type
	// +optional
	Conditions []metav1.Condition `json:"conditions,omitempty"`
}

// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:shortName=demo

// DemoResource is the stub target the demo provisions.
type DemoResource struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`
	Spec              DemoResourceSpec   `json:"spec"`
	Status            DemoResourceStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true

// DemoResourceList is a list of DemoResource.
type DemoResourceList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []DemoResource `json:"items"`
}

func init() { SchemeBuilder.Register(&DemoResource{}, &DemoResourceList{}) }
