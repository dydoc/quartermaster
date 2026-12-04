defmodule Portal.Requests do
  @moduledoc """
  Builds and submits a `ResourceRequest` for a catalogue entry.

  The request snapshots `targetCRD`, `parameterSchema` and `approvalPolicy` from the
  catalogue entry (they are immutable afterwards), carries the approvers resolved by
  `Portal.ApproverResolver`, and names the signed-in user as requester. The write goes
  through the gateway with the user's own token, never a service credential.
  """
  alias Portal.{ApproverResolver, Gateway}

  # Dev: one cluster is both management and target; Rancher cluster objects are faked.
  @namespace "portal"
  @target_cluster "local"

  @doc """
  The `ResourceRequest` for a `create` of `entry` with validated `parameters`.
  `user` is the session user: `spec.requester` is `user.username`, the identity the
  API server knows (`preferred_username`), not the email.
  """
  @spec build_create(Portal.Catalogue.entry(), map(), map()) ::
          {:ok, map()} | {:error, ApproverResolver.error()}
  def build_create(entry, parameters, user) do
    spec = entry.raw["spec"] || %{}

    with {:ok, stages} <- ApproverResolver.resolve(spec["approvalPolicy"]) do
      {:ok,
       %{
         "apiVersion" => "portal.example.com/v1",
         "kind" => "ResourceRequest",
         "metadata" => %{"generateName" => entry.name <> "-", "namespace" => @namespace},
         "spec" =>
           %{
             "action" => "create",
             "resourceType" => entry.name,
             "targetCluster" => @target_cluster,
             "targetCRD" => spec["targetCRD"],
             "parameters" => parameters,
             "approvalPolicy" => spec["approvalPolicy"],
             "approvalStages" => stages,
             "requester" => user.username
           }
           |> put_present("parameterSchema", spec["parameterSchema"])
       }}
    end
  end

  @doc "Creates the request as the user. Returns the gateway's `{:ok, object}` or `{:error, reason}`."
  def submit(request, %{access_token: token}) when is_binary(token),
    do: Gateway.create_request(request, token)

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)
end
