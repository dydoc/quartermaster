defmodule Portal.ApproverResolver do
  @moduledoc """
  Turns a catalogue's `spec.approvalPolicy` into the per-stage approval data a
  `ResourceRequest` carries in `spec.approvalStages`.

  Each resolved stage is a map with string keys, the same JSON the gateway and the
  CRD use:

      %{"name" => "stage-a", "resolvedGroups" => ["approvers-a"], "requiredApprovals" => 1}

    * `idpGroup` values are copied into `resolvedGroups`.
    * `explicitUsers` values are copied into `resolvedUsers`.
    * `teamLabel` needs the target cluster's labels and is a stretch goal: it
      returns `{:error, {:unsupported_approver_type, "teamLabel"}}` for now.

  Groups are never expanded into member identities. The result is written once at
  submission and never re-evaluated. A key is left out when its list is empty, so
  the output matches what the CRD stores.
  """

  @type stage :: %{required(String.t()) => term()}
  @type error ::
          :no_stages
          | {:unsupported_approver_type, String.t()}
          | {:invalid_stage, String.t(), :no_approvers | :required_approvals | :not_enough_users}

  @doc "Resolves every stage of `policy` (the decoded `spec.approvalPolicy` map)."
  @spec resolve(map()) :: {:ok, [stage()]} | {:error, error()}
  def resolve(%{"stages" => [_ | _] = stages}) do
    stages
    |> Enum.reduce_while({:ok, []}, fn stage, {:ok, acc} ->
      case resolve_stage(stage) do
        {:ok, resolved} -> {:cont, {:ok, [resolved | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, resolved} -> {:ok, Enum.reverse(resolved)}
      error -> error
    end
  end

  def resolve(_policy), do: {:error, :no_stages}

  defp resolve_stage(%{"name" => name} = stage) do
    approvers = List.wrap(stage["approvers"])

    with {:ok, required} <- required_approvals(name, stage["requiredApprovals"]),
         {:ok, groups} <- collect(approvers, "idpGroup"),
         {:ok, users} <- collect(approvers, "explicitUsers"),
         :ok <- check_pool(name, required, groups, users) do
      {:ok,
       %{"name" => name, "requiredApprovals" => required}
       |> put_unless_empty("resolvedGroups", groups)
       |> put_unless_empty("resolvedUsers", users)}
    end
  end

  defp resolve_stage(_stage), do: {:error, {:invalid_stage, "", :no_approvers}}

  defp required_approvals(_name, n) when is_integer(n) and n >= 1, do: {:ok, n}
  defp required_approvals(name, _), do: {:error, {:invalid_stage, name, :required_approvals}}

  # Values of every approver entry of `type`; an unsupported type fails the whole policy.
  defp collect(approvers, type) do
    Enum.reduce_while(approvers, {:ok, []}, fn approver, {:ok, acc} ->
      case approver["type"] do
        ^type -> {:cont, {:ok, acc ++ List.wrap(approver["values"])}}
        t when t in ["idpGroup", "explicitUsers"] -> {:cont, {:ok, acc}}
        t -> {:halt, {:error, {:unsupported_approver_type, to_string(t)}}}
      end
    end)
    |> case do
      {:ok, values} -> {:ok, values |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq()}
      error -> error
    end
  end

  # A stage nobody can approve would hang forever; and N approvals from fewer than
  # N named users (with no group to draw from) can never be reached.
  defp check_pool(name, _required, [], []), do: {:error, {:invalid_stage, name, :no_approvers}}

  defp check_pool(name, required, [], users) when length(users) < required,
    do: {:error, {:invalid_stage, name, :not_enough_users}}

  defp check_pool(_name, _required, _groups, _users), do: :ok

  defp put_unless_empty(map, _key, []), do: map
  defp put_unless_empty(map, key, list), do: Map.put(map, key, list)
end
