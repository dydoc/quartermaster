defmodule Portal.AuthTest do
  use ExUnit.Case, async: true

  alias Portal.Auth

  test "maps OIDC claims to the session user, including groups" do
    claims = %{
      "sub" => "abc",
      "preferred_username" => "bob",
      "email" => "bob@example.test",
      "groups" => ["approvers-a"]
    }

    assert %{sub: "abc", username: "bob", groups: ["approvers-a"], access_token: "tok"} =
             Auth.user_from_claims(claims, "tok")
  end

  test "a user without a groups claim has no groups" do
    assert %{groups: []} = Auth.user_from_claims(%{"sub" => "x"}, "t")
  end

  test "callback with a mismatched state is rejected before any token exchange" do
    pending = %{state: "good", nonce: "n", verifier: "v"}
    assert {:error, :state_mismatch} = Auth.finish_login("code", "evil", pending)
  end

  test "callback without a pending login is rejected" do
    assert {:error, :no_pending_login} = Auth.finish_login("code", "s", nil)
  end

  test "session data keeps the ID token (needed for logout) alongside the access token" do
    token = %{
      id: %{token: "id.jwt", claims: %{"sub" => "x"}},
      access: %{token: "acc", expires: 300}
    }

    assert %{id_token: "id.jwt", access_token: "acc"} = Auth.session_data(token)
  end

  test "no logout URL without an ID token, so logout falls back to local only" do
    assert :error = Auth.logout_url(nil)
    assert :error = Auth.logout_url(%{username: "x"})
  end
end
