package v1

import (
	apiextensionsv1 "k8s.io/apiextensions-apiserver/pkg/apis/apiextensions/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

// TargetCRD identifies the CRD type provisioned on target clusters.
type TargetCRD struct {
	// +kubebuilder:validation:Required
	Group string `json:"group"`
	// +kubebuilder:validation:Required
	Version string `json:"version"`
	// +kubebuilder:validation:Required
	Kind string `json:"kind"`
	// InstanceNamePrefix is prepended to the create request UID to name the target instance.
	// Include the separator, e.g. "demo-".
	// +kubebuilder:validation:Required
	// +kubebuilder:validation:XValidation:rule="size(self) + 36 <= 63",message="instanceNamePrefix + UID (36) must fit a 63-char DNS label"
	InstanceNamePrefix string `json:"instanceNamePrefix"`
}

// ApproverType selects how an approver entry is interpreted.
// +kubebuilder:validation:Enum=idpGroup;explicitUsers;teamLabel
type ApproverType string

const (
	ApproverIdpGroup      ApproverType = "idpGroup"
	ApproverExplicitUsers ApproverType = "explicitUsers"
	ApproverTeamLabel     ApproverType = "teamLabel"
)

// Approver is one entry in a stage's approver pool.
// +kubebuilder:validation:XValidation:rule="self.type == 'teamLabel' || (has(self.values) && size(self.values) >= 1)",message="values is required (min 1) for idpGroup and explicitUsers"
type Approver struct {
	Type ApproverType `json:"type"`
	// Group IDs (idpGroup), user identities (explicitUsers) or label-value allowlist (teamLabel).
	// +optional
	// +kubebuilder:validation:MaxItems=20
	// +kubebuilder:validation:items:MaxLength=256
	Values []string `json:"values,omitempty"`
	// LabelKey is the cluster label read for teamLabel (default portal.example.com/team). Stretch.
	// +optional
	LabelKey string `json:"labelKey,omitempty"`
	// GroupClaimTemplate maps a team label value to a group id, using {team}. Stretch.
	// +optional
	GroupClaimTemplate string `json:"groupClaimTemplate,omitempty"`
}

// ApprovalStagePolicy is one stage of the approval DAG.
type ApprovalStagePolicy struct {
	// +kubebuilder:validation:Pattern=`^[a-z][a-z0-9-]*$`
	// +kubebuilder:validation:MaxLength=63
	Name string `json:"name"`
	// DependsOn lists earlier stages that must complete first; empty means active on submission.
	// +optional
	// +kubebuilder:validation:MaxItems=10
	// +kubebuilder:validation:items:MaxLength=63
	DependsOn []string `json:"dependsOn,omitempty"`
	// +kubebuilder:validation:Minimum=1
	RequiredApprovals int32 `json:"requiredApprovals"`
	// +kubebuilder:validation:MinItems=1
	// +kubebuilder:validation:MaxItems=10
	Approvers []Approver `json:"approvers"`
}

// ApprovalPolicy is the multi-stage approval policy of a catalogue entry.
// +kubebuilder:validation:XValidation:rule="self.stages.all(s, self.stages.filter(t, t.name == s.name).size() == 1)",message="stage names must be unique"
// +kubebuilder:validation:XValidation:rule="!self.stages.exists(s, s.approvers.exists(a, a.type != 'explicitUsers')) || (has(self.groupsClaim) && size(self.groupsClaim) > 0)",message="groupsClaim is required when any stage uses a group-type approver"
type ApprovalPolicy struct {
	// GroupsClaim is the OIDC claim checked for group membership at approval time.
	// +optional
	// +kubebuilder:validation:MaxLength=64
	GroupsClaim string `json:"groupsClaim,omitempty"`
	// +kubebuilder:validation:MinItems=1
	// +kubebuilder:validation:MaxItems=10
	Stages []ApprovalStagePolicy `json:"stages"`
}

// QuotaLimits are per-scope limits.
type QuotaLimits struct {
	// +optional
	MaxActive *int32 `json:"maxActive,omitempty"`
	// +optional
	MaxProvisioned *int32 `json:"maxProvisioned,omitempty"`
}

// TeamQuota is a QuotaLimits scoped to a team claim.
type TeamQuota struct {
	// TeamClaim is the OIDC claim naming the user's team.
	// +kubebuilder:validation:MinLength=1
	TeamClaim   string `json:"teamClaim"`
	QuotaLimits `json:",inline"`
}

// Quota is optional soft quota (stretch).
type Quota struct {
	// +optional
	PerUser *QuotaLimits `json:"perUser,omitempty"`
	// +optional
	PerTeam *TeamQuota `json:"perTeam,omitempty"`
}

// ResourceCatalogueSpec is admin-written configuration.
type ResourceCatalogueSpec struct {
	// +kubebuilder:validation:MinLength=1
	DisplayName string `json:"displayName"`
	// +optional
	Description string    `json:"description,omitempty"`
	TargetCRD   TargetCRD `json:"targetCRD"`
	// ClusterSelector selects eligible target clusters at submission time.
	// +optional
	ClusterSelector *metav1.LabelSelector `json:"clusterSelector,omitempty"`
	// ParameterSchema is an OpenAPI v3 schema for user parameters (x-kubernetes-validations allowed).
	// +kubebuilder:validation:Type=object
	// +kubebuilder:pruning:PreserveUnknownFields
	ParameterSchema apiextensionsv1.JSON `json:"parameterSchema"`
	// +optional
	Quota          *Quota         `json:"quota,omitempty"`
	ApprovalPolicy ApprovalPolicy `json:"approvalPolicy"`
}

// +kubebuilder:object:root=true
// +kubebuilder:resource:scope=Cluster,shortName=rcat
// +kubebuilder:printcolumn:name="Display",type=string,JSONPath=`.spec.displayName`

// ResourceCatalogue defines what can be requested. No status, no controller.
type ResourceCatalogue struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`
	Spec              ResourceCatalogueSpec `json:"spec"`
}

// +kubebuilder:object:root=true

// ResourceCatalogueList is a list of ResourceCatalogue.
type ResourceCatalogueList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []ResourceCatalogue `json:"items"`
}

func init() { SchemeBuilder.Register(&ResourceCatalogue{}, &ResourceCatalogueList{}) }
