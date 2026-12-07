defmodule Portal.ApproverResolverTest do
  use ExUnit.Case, async: true

  alias Portal.ApproverResolver

  defp policy(stages), do: %{"groupsClaim" => "groups", "stages" => stages}

  defp stage(name, approvers, extra \\ %{}) do
    Map.merge(%{"name" => name, "requiredApprovals" => 1, "approvers" => approvers}, extra)
  end

  defp group(values), do: %{"type" => "idpGroup", "values" => values}
  defp users(values), do: %{"type" => "explicitUsers", "values" => values}

  test "the demo catalogue policy resolves to the fixture's approvalStages" do
    demo =
      policy([
        stage("stage-a", [group(["approvers-a"])]),
        stage("stage-b", [group(["approvers-b"])], %{"dependsOn" => ["stage-a"]})
      ])

    assert {:ok,
            [
              %{
                "name" => "stage-a",
                "resolvedGroups" => ["approvers-a"],
                "requiredApprovals" => 1
              },
              %{
                "name" => "stage-b",
                "resolvedGroups" => ["approvers-b"],
                "requiredApprovals" => 1
              }
            ]} = ApproverResolver.resolve(demo)
  end

  test "empty lists are left out, as the CRD stores them" do
    {:ok, [resolved]} = ApproverResolver.resolve(policy([stage("s", [group(["g"])])]))
    refute Map.has_key?(resolved, "resolvedUsers")

    {:ok, [resolved]} = ApproverResolver.resolve(policy([stage("s", [users(["bob"])])]))
    refute Map.has_key?(resolved, "resolvedGroups")
    assert resolved["resolvedUsers"] == ["bob"]
  end

  test "groups and users in one stage, several entries merged, duplicates dropped, order kept" do
    approvers = [group(["b", "a"]), group(["a", "c"]), users(["bob", "bob", "carol"])]
    {:ok, [resolved]} = ApproverResolver.resolve(policy([stage("s", approvers)]))

    assert resolved["resolvedGroups"] == ["b", "a", "c"]
    assert resolved["resolvedUsers"] == ["bob", "carol"]
  end

  test "requiredApprovals is carried over" do
    {:ok, [resolved]} =
      ApproverResolver.resolve(policy([stage("s", [group(["g"])], %{"requiredApprovals" => 3})]))

    assert resolved["requiredApprovals"] == 3
  end

  test "teamLabel is not supported yet" do
    approvers = [%{"type" => "teamLabel", "labelKey" => "portal.example.com/team"}]

    assert {:error, {:unsupported_approver_type, "teamLabel"}} =
             ApproverResolver.resolve(policy([stage("s", approvers)]))
  end

  test "an unknown approver type is refused" do
    assert {:error, {:unsupported_approver_type, "wizard"}} =
             ApproverResolver.resolve(policy([stage("s", [%{"type" => "wizard"}])]))
  end

  test "a stage nobody can approve is refused" do
    assert {:error, {:invalid_stage, "s", :no_approvers}} =
             ApproverResolver.resolve(policy([stage("s", [group([])])]))

    assert {:error, {:invalid_stage, "s", :no_approvers}} =
             ApproverResolver.resolve(policy([stage("s", [])]))
  end

  test "more approvals required than named users, with no group to draw from, is refused" do
    two_of_one = stage("s", [users(["bob"])], %{"requiredApprovals" => 2})

    assert {:error, {:invalid_stage, "s", :not_enough_users}} =
             ApproverResolver.resolve(policy([two_of_one]))

    # a group can supply more people, so this one is fine
    with_group = stage("s", [users(["bob"]), group(["g"])], %{"requiredApprovals" => 2})
    assert {:ok, _} = ApproverResolver.resolve(policy([with_group]))
  end

  test "requiredApprovals must be a positive integer" do
    for bad <- [0, -1, nil, "1"] do
      assert {:error, {:invalid_stage, "s", :required_approvals}} =
               ApproverResolver.resolve(
                 policy([stage("s", [group(["g"])], %{"requiredApprovals" => bad})])
               )
    end
  end

  test "a policy without stages is refused" do
    assert {:error, :no_stages} = ApproverResolver.resolve(policy([]))
    assert {:error, :no_stages} = ApproverResolver.resolve(%{})
    assert {:error, :no_stages} = ApproverResolver.resolve(nil)
  end

  test "the first failing stage stops the policy" do
    stages = [stage("ok", [group(["g"])]), stage("bad", [])]

    assert {:error, {:invalid_stage, "bad", :no_approvers}} =
             ApproverResolver.resolve(policy(stages))
  end
end
