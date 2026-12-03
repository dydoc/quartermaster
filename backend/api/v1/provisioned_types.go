package v1

import (
	apiextensionsv1 "k8s.io/apiextensions-apiserver/pkg/apis/apiextensions/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

// ProvisionedPhase is the controller-owned state of a ProvisionedResource.
// +kubebuilder:validation:Enum=provisioned;updating;degraded;unknown;deleting
type ProvisionedPhase string

const (
	ProvisionedProvisioned ProvisionedPhase = "provisioned"
	ProvisionedUpdating    ProvisionedPhase = "updating"
	ProvisionedDegraded    ProvisionedPhase = "degraded"
	ProvisionedUnknown     ProvisionedPhase = "unknown"
	ProvisionedDeleting    ProvisionedPhase = "deleting"
)

// InstanceRef is GVR + namespace + name of the target instance.
type InstanceRef struct {
	Group    string `json:"group"`
	Version  string `json:"version"`
	Resource string `json:"resource"`
	// +optional
	Namespace string `json:"namespace,omitempty"`
	Name      string `json:"name"`
}

// ProvisionedResourceSpec is written by the controller only.
type ProvisionedResourceSpec struct {
	ResourceType  string      `json:"resourceType"`
	TargetCluster string      `json:"targetCluster"`
	TargetRef     InstanceRef `json:"targetRef"`
	// AppliedParameters are the parameters confirmed operational.
	// +kubebuilder:validation:Type=object
	// +kubebuilder:pruning:PreserveUnknownFields
	// +optional
	AppliedParameters *apiextensionsv1.JSON `json:"appliedParameters,omitempty"`
}

// ProvisionedResourceStatus is the controller's view of health.
type ProvisionedResourceStatus struct {
	// +optional
	Phase ProvisionedPhase `json:"phase,omitempty"`
}

// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:shortName=pr
// +kubebuilder:printcolumn:name="Type",type=string,JSONPath=`.spec.resourceType`
// +kubebuilder:printcolumn:name="Phase",type=string,JSONPath=`.status.phase`

// ProvisionedResource records a resource confirmed Ready on a target cluster.
type ProvisionedResource struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`
	Spec              ProvisionedResourceSpec   `json:"spec"`
	Status            ProvisionedResourceStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true

// ProvisionedResourceList is a list of ProvisionedResource.
type ProvisionedResourceList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []ProvisionedResource `json:"items"`
}

func init() { SchemeBuilder.Register(&ProvisionedResource{}, &ProvisionedResourceList{}) }
