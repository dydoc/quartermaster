defmodule Portal.AuthTest do
  use ExUnit.Case, async: false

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

  describe "request_opts/0" do
    setup do
      original = Application.get_env(:portal, Auth)
      on_exit(fn -> Application.put_env(:portal, Auth, original) end)
      {:ok, original: original}
    end

    defp put_ca_file(original, value),
      do: Application.put_env(:portal, Auth, Keyword.put(original, :ca_file, value))

    test "no CA file leaves oidcc's defaults alone", %{original: original} do
      put_ca_file(original, nil)
      assert Auth.request_opts() == %{}
    end

    test "a CA file pins trust to it and keeps certificate verification on", %{original: original} do
      path = Path.join(System.tmp_dir!(), "portal-auth-test-ca.pem")
      File.write!(path, "not a real pem, only existence is checked here")
      on_exit(fn -> File.rm(path) end)

      put_ca_file(original, path)

      assert %{ssl: ssl} = Auth.request_opts()
      assert ssl[:verify] == :verify_peer
      assert ssl[:cacertfile] == String.to_charlist(path)
    end

    test "a configured but missing CA file fails loudly instead of trusting the system store", %{
      original: original
    } do
      put_ca_file(original, "/nonexistent/ca.crt")
      assert_raise RuntimeError, ~r/OIDC_CA_FILE .* does not exist/, fn -> Auth.request_opts() end
    end
  end
end
