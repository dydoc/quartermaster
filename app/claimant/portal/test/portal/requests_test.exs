defmodule Portal.RequestsTest do
  use ExUnit.Case, async: true

  alias Portal.Requests

  @policy %{
    "groupsClaim" => "groups",
    "stages" => [
      %{
        "name" => "stage-a",
        "requiredApprovals" => 1,
        "approvers" => [%{"type" => "idpGroup", "values" => ["approvers-a"]}]
      },
      %{
        "name" => "stage-b",
        "dependsOn" => ["stage-a"],
        "requiredApprovals" => 1,
        "approvers" => [%{"type" => "idpGroup", "values" => ["approvers-b"]}]
      }
    ]
  }
  @target %{
    "group" => "demo.portal.example.com",
    "version" => "v1",
    "kind" => "DemoResource",
    "instanceNamePrefix" => "demo-"
  }
  @schema %{"type" => "object", "properties" => %{"message" => %{"type" => "string"}}}

  defp entry(spec_overrides \\ %{}) do
    spec =
      Map.merge(
        %{"targetCRD" => @target, "parameterSchema" => @schema, "approvalPolicy" => @policy},
        spec_overrides
      )

    %{name: "demo-resource", display_name: "Demo", description: nil, raw: %{"spec" => spec}}
  end

  # username is what the API server knows; email must not leak into spec.requester
  @user %{username: "alice", email: "alice@example.test", access_token: "tok"}

  test "builds a create request that snapshots the catalogue entry" do
    assert {:ok, req} = Requests.build_create(entry(), %{"message" => "hi"}, @user)

    assert req["apiVersion"] == "portal.example.com/v1"
    assert req["kind"] == "ResourceRequest"
    assert req["metadata"] == %{"generateName" => "demo-resource-", "namespace" => "portal"}

    spec = req["spec"]
    assert spec["action"] == "create"
    assert spec["resourceType"] == "demo-resource"
    assert spec["targetCluster"] == "local"
    assert spec["targetCRD"] == @target
    assert spec["parameterSchema"] == @schema
    assert spec["parameters"] == %{"message" => "hi"}
    assert spec["approvalPolicy"] == @policy
    assert spec["requester"] == "alice"

    assert [
             %{
               "name" => "stage-a",
               "resolvedGroups" => ["approvers-a"],
               "requiredApprovals" => 1
             },
             %{"name" => "stage-b", "resolvedGroups" => ["approvers-b"], "requiredApprovals" => 1}
           ] = spec["approvalStages"]
  end

  test "leaves parameterSchema out when the catalogue has none" do
    {:ok, req} = Requests.build_create(entry(%{"parameterSchema" => nil}), %{}, @user)
    refute Map.has_key?(req["spec"], "parameterSchema")
  end

  test "an unsupported approver type is returned, not submitted" do
    policy = put_in(@policy, ["stages", Access.at(0), "approvers"], [%{"type" => "teamLabel"}])

    assert {:error, {:unsupported_approver_type, "teamLabel"}} =
             Requests.build_create(entry(%{"approvalPolicy" => policy}), %{}, @user)
  end

  test "submit forwards the user's token to the gateway" do
    Req.Test.stub(Portal.Gateway, fn conn ->
      assert ["tok"] = Plug.Conn.get_req_header(conn, "x-user-token")
      assert conn.method == "POST" and conn.request_path == "/requests"

      conn
      |> Plug.Conn.put_status(201)
      |> Req.Test.json(%{"metadata" => %{"name" => "demo-resource-x"}})
    end)

    assert {:ok, _} = Requests.submit(%{"kind" => "ResourceRequest"}, @user)
  end
end
