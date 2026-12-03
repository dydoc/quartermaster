defmodule Portal.SessionStoreTest do
  use ExUnit.Case, async: true

  alias Portal.SessionStore

  test "stores and fetches under an opaque random id" do
    id = SessionStore.put(%{username: "alice"}, 60)
    assert byte_size(id) >= 43
    assert {:ok, %{username: "alice"}} = SessionStore.get(id)
    refute id =~ "alice"
  end

  test "ids are unique" do
    a = SessionStore.put(%{}, 60)
    b = SessionStore.put(%{}, 60)
    assert a != b
  end

  test "unknown, nil and deleted ids are :error" do
    assert :error = SessionStore.get("nope")
    assert :error = SessionStore.get(nil)
    id = SessionStore.put(%{}, 60)
    :ok = SessionStore.delete(id)
    assert :error = SessionStore.get(id)
  end

  test "expired sessions are rejected and removed" do
    id = SessionStore.put(%{}, 60)
    # force expiry
    :ets.update_element(Portal.SessionStore, id, {3, System.system_time(:second) - 1})
    assert :error = SessionStore.get(id)
    assert :ets.lookup(Portal.SessionStore, id) == []
  end
end
