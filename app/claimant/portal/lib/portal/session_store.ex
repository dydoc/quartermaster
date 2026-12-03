defmodule Portal.SessionStore do
  @moduledoc """
  Server-side session store (ETS behind a GenServer).

  The browser only ever holds an opaque, random session id (in the encrypted
  Phoenix session cookie). The user's OIDC access token and identity claims
  stay here. A Phoenix restart empties the store, which means a re-login.
  This is accepted for the demo (ADR 0001, "Demo operating decisions").
  """
  use GenServer

  @table __MODULE__
  @sweep_ms 60_000

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Stores `data` and returns a new opaque session id. `ttl_seconds` bounds the
  session lifetime (use the access token's remaining lifetime).
  """
  @spec put(map(), pos_integer()) :: String.t()
  def put(data, ttl_seconds) when is_map(data) and ttl_seconds > 0 do
    id = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
    :ets.insert(@table, {id, data, now() + ttl_seconds})
    id
  end

  @doc "Returns `{:ok, data}` for a live session, `:error` if unknown or expired."
  @spec get(String.t() | nil) :: {:ok, map()} | :error
  def get(id) when is_binary(id) do
    case :ets.lookup(@table, id) do
      [{^id, data, expires_at}] ->
        if expires_at > now() do
          {:ok, data}
        else
          delete(id)
          :error
        end

      [] ->
        :error
    end
  end

  def get(_), do: :error

  @spec delete(String.t() | nil) :: :ok
  def delete(id) when is_binary(id) do
    :ets.delete(@table, id)
    :ok
  end

  def delete(_), do: :ok

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    Process.send_after(self(), :sweep, @sweep_ms)
    {:ok, %{}}
  end

  @impl true
  def handle_info(:sweep, state) do
    # delete every row whose expiry is in the past
    :ets.select_delete(@table, [{{:_, :_, :"$1"}, [{:<, :"$1", now()}], [true]}])
    Process.send_after(self(), :sweep, @sweep_ms)
    {:noreply, state}
  end

  defp now, do: System.system_time(:second)
end
