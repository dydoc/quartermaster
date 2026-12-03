package v1

import (
	apiextensionsv1 "k8s.io/apiextensions-apiserver/pkg/apis/apiextensions/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
)

// RequestAction is what a ResourceRequest asks for.
// +kubebuilder:validation:Enum=create;update;delete
type RequestAction string

const (
	ActionCreate RequestAction = "create"
	ActionUpdate RequestAction = "update"
	ActionDelete RequestAction = "delete"
)

// RequestPhase is the controller-owned lifecycle phase of a ResourceRequest.
// +kubebuilder:validation:Enum=pending;approved;rejected;provisioning;provisioned;rolling_back;failed;rollback_failed
type RequestPhase string

const (
	RequestPending        RequestPhase = "pending"
	RequestApproved       RequestPhase = "approved"
	RequestRejected       RequestPhase = "rejected"
	RequestProvisioning   RequestPhase = "provisioning"
	RequestProvisioned    RequestPhase = "provisioned"
	RequestRollingBack    RequestPhase = "rolling_back"
	RequestFailed         RequestPhase = "failed"
	RequestRollbackFailed RequestPhase = "rollback_failed"
)

// StageState is the state of one approval stage.
// +kubebuilder:validation:Enum=pending;active;completed;rejected
type StageState string

const (
	StagePending   StageState = "pending"
	StageActive    StageState = "active"
	StageCompleted StageState = "completed"
	StageRejected  StageState = "rejected"
)

// DecisionAction is an approver's choice.
// +kubebuilder:validation:Enum=approve;reject
type DecisionAction string

const (
	DecisionApprove DecisionAction = "approve"
	DecisionReject  DecisionAction = "reject"
)

// TargetRef points at the ProvisionedResource an update/delete acts on.
type TargetRef struct {
	// +kubebuilder:validation:MinLength=1
	Name string    `json:"name"`
	UID  types.UID `json:"uid"`
}

// ResolvedStage is per-stage approval data resolved at submission by the Approver Resolver.
type ResolvedStage struct {
	Name string `json:"name"`
	// +optional
	ResolvedGroups []string `json:"resolvedGroups,omitempty"`
	// +optional
	ResolvedUsers []string `json:"resolvedUsers,omitempty"`
	// +kubebuilder:validation:Minimum=1
	RequiredApprovals int32 `json:"requiredApprovals"`
}

// ResourceRequestSpec is immutable after creation (each governance field carries a CEL rule).
// +kubebuilder:validation:XValidation:rule="self.action == 'create' || has(self.targetRef)",message="targetRef is required for update and delete"
type ResourceRequestSpec struct {
	// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="action is immutable"
	Action RequestAction `json:"action"`
	// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="targetRef is immutable"
	// +optional
	TargetRef *TargetRef `json:"targetRef,omitempty"`
	// ResourceType is the ResourceCatalogue entry name.
	// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="resourceType is immutable"
	ResourceType string `json:"resourceType"`
	// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="targetCluster is immutable"
	TargetCluster string `json:"targetCluster"`
	// TargetCRD is a snapshot from the catalogue.
	// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="targetCRD is immutable"
	TargetCRD TargetCRD `json:"targetCRD"`
	// ParameterSchema is a snapshot of the catalogue schema, for audit.
	// +kubebuilder:validation:Type=object
	// +kubebuilder:pruning:PreserveUnknownFields
	// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="parameterSchema is immutable"
	// +optional
	ParameterSchema *apiextensionsv1.JSON `json:"parameterSchema,omitempty"`
	// Parameters is the desired configuration.
	// +kubebuilder:validation:Type=object
	// +kubebuilder:pruning:PreserveUnknownFields
	// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="parameters is immutable"
	// +optional
	Parameters *apiextensionsv1.JSON `json:"parameters,omitempty"`
	// PreviousParameters snapshots current config (update only).
	// +kubebuilder:validation:Type=object
	// +kubebuilder:pruning:PreserveUnknownFields
	// +optional
	PreviousParameters *apiextensionsv1.JSON `json:"previousParameters,omitempty"`
	// PreviousGeneration is the ProvisionedResource generation at snapshot time (update only).
	// +optional
	PreviousGeneration *int64 `json:"previousGeneration,omitempty"`
	// ApprovalPolicy is a snapshot from the catalogue.
	// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="approvalPolicy is immutable"
	ApprovalPolicy ApprovalPolicy `json:"approvalPolicy"`
	// ApprovalStages is resolved per-stage approver data.
	// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="approvalStages is immutable"
	// +kubebuilder:validation:MinItems=1
	ApprovalStages []ResolvedStage `json:"approvalStages"`
	// Requester is the OIDC identity of the submitter.
	// +kubebuilder:validation:XValidation:rule="self == oldSelf",message="requester is immutable"
	// +kubebuilder:validation:MinLength=1
	Requester string `json:"requester"`
}

// Decision is one approve/reject action.
type Decision struct {
	Approver  string         `json:"approver"`
	Timestamp metav1.Time    `json:"timestamp"`
	Action    DecisionAction `json:"action"`
}

// StageStatus is the approval state of one stage. Approvers append Decisions; the controller owns State.
type StageStatus struct {
	Name  string     `json:"name"`
	State StageState `json:"state"`
	// +optional
	Decisions []Decision `json:"decisions,omitempty"`
}

// ResourceRequestStatus: phase, state and failureReason are controller-owned.
type ResourceRequestStatus struct {
	// +optional
	Phase RequestPhase `json:"phase,omitempty"`
	// +optional
	NotificationSent bool `json:"notificationSent,omitempty"`
	// +optional
	ApprovalStages []StageStatus `json:"approvalStages,omitempty"`
	// +optional
	FailureReason string `json:"failureReason,omitempty"`
}

// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:shortName=rr
// +kubebuilder:printcolumn:name="Type",type=string,JSONPath=`.spec.resourceType`
// +kubebuilder:printcolumn:name="Action",type=string,JSONPath=`.spec.action`
// +kubebuilder:printcolumn:name="Requester",type=string,JSONPath=`.spec.requester`
// +kubebuilder:printcolumn:name="Phase",type=string,JSONPath=`.status.phase`

// ResourceRequest is the full lifecycle of one request.
type ResourceRequest struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`
	Spec              ResourceRequestSpec   `json:"spec"`
	Status            ResourceRequestStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true

// ResourceRequestList is a list of ResourceRequest.
type ResourceRequestList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []ResourceRequest `json:"items"`
}

func init() { SchemeBuilder.Register(&ResourceRequest{}, &ResourceRequestList{}) }
