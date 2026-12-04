defmodule Portal.Catalogue do
  @moduledoc """
  The resource catalogue as the UI needs it, read through the gateway.

  Catalogue entries are admin-written and rarely change, so they are read on demand
  (design: the Catalogue Handler bypasses the informer cache). `:raw` keeps the whole
  `ResourceCatalogue` object: the submit form snapshots `targetCRD`,
  `parameterSchema` and `approvalPolicy` from it into the request.
  """
  alias Portal.Gateway

  @type entry :: %{
          name: String.t(),
          display_name: String.t(),
          description: String.t() | nil,
          raw: map()
        }

  @spec list() :: {:ok, [entry()]} | {:error, term()}
  def list do
    with {:ok, %{"items" => items}} when is_list(items) <- Gateway.list_catalogue() do
      {:ok, items |> Enum.map(&entry/1) |> Enum.sort_by(& &1.display_name)}
    else
      {:ok, _unexpected} -> {:error, :unexpected_response}
      {:error, _} = error -> error
    end
  end

  @spec get(String.t()) :: {:ok, entry()} | {:error, :not_found | term()}
  def get(name) do
    with {:ok, entries} <- list() do
      case Enum.find(entries, &(&1.name == name)) do
        nil -> {:error, :not_found}
        entry -> {:ok, entry}
      end
    end
  end

  defp entry(%{"metadata" => %{"name" => name}} = raw) do
    spec = raw["spec"] || %{}

    %{
      name: name,
      display_name: spec["displayName"] || name,
      description: spec["description"],
      raw: raw
    }
  end
end
