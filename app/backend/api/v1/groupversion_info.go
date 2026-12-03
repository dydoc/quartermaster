// Package v1 holds the portal CRD types: the contract between the Portal UI
// (through the gateway) and the Approval Controller.
// +kubebuilder:object:generate=true
// +groupName=portal.example.com
package v1

import (
	"k8s.io/apimachinery/pkg/runtime/schema"
	"sigs.k8s.io/controller-runtime/pkg/scheme"
)

const (
	// LabelResourceType filters ProvisionedResources by catalogue entry.
	LabelResourceType = "portal.example.com/resource-type"
	// LabelCreatedByRequest is the UID of the originating create ResourceRequest.
	LabelCreatedByRequest = "portal.example.com/created-by-request"
	// LabelLastUpdatedByRequest is the UID of the latest successful update request.
	LabelLastUpdatedByRequest = "portal.example.com/last-updated-by-request"
	// LabelTargetProvisionedResource is the UID of the ProvisionedResource an update/delete request acts on.
	LabelTargetProvisionedResource = "portal.example.com/target-provisioned-resource"
	// FinalizerDeprovisioning is held on ProvisionedResource until the target instance is gone.
	FinalizerDeprovisioning = "portal.example.com/deprovisioning"
)

var (
	// GroupVersion is the group/version used to register these objects.
	GroupVersion = schema.GroupVersion{Group: "portal.example.com", Version: "v1"}

	// SchemeBuilder registers the types with a runtime.Scheme.
	SchemeBuilder = &scheme.Builder{GroupVersion: GroupVersion}

	// AddToScheme adds the types to a scheme.
	AddToScheme = SchemeBuilder.AddToScheme
)
