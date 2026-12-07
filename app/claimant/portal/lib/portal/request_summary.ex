defmodule Portal.RequestSummary do
  @moduledoc "Flattens a gateway `ResourceRequest` object into what the requests list shows."

  @type t :: %{
          name: String.t(),
          resource_type: String.t() | nil,
          requester: String.t() | nil,
          phase: String.t(),
          created: String.t() | nil
        }

  @spec list() :: {:ok, [t()]} | {:error, term()}
  def list do
    with {:ok, %{"items" => items}} when is_list(items) <- Portal.Gateway.list_requests() do
      {:ok, items |> Enum.map(&summarize/1) |> Enum.sort_by(& &1.name)}
    else
      {:ok, _} -> {:error, :unexpected_response}
      {:error, _} = error -> error
    end
  end

  def summarize(%{"metadata" => meta} = obj) do
    spec = obj["spec"] || %{}

    %{
      name: meta["name"],
      resource_type: spec["resourceType"],
      requester: spec["requester"],
      phase: get_in(obj, ["status", "phase"]) || "Unknown",
      created: meta["creationTimestamp"]
    }
  end
end
