defmodule PortalWeb.CatalogueLiveTest do
  use PortalWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup {Req.Test, :set_req_test_to_shared}

  @demo %{
    "metadata" => %{"name" => "demo-resource"},
    "spec" => %{
      "displayName" => "Demo resource",
      "description" => "Stub resource.",
      "targetCRD" => %{
        "group" => "demo.portal.example.com",
        "version" => "v1",
        "kind" => "DemoResource"
      },
      "parameterSchema" => %{
        "type" => "object",
        "required" => ["message"],
        "properties" => %{
          "message" => %{"type" => "string", "minLength" => 1, "maxLength" => 100}
        }
      },
      "approvalPolicy" => %{
        "groupsClaim" => "groups",
        "stages" => [
          %{
            "name" => "stage-a",
            "requiredApprovals" => 1,
            "approvers" => [%{"type" => "idpGroup", "values" => ["approvers-a"]}]
          }
        ]
      }
    }
  }

  defp stub_catalogue(items \\ [@demo]) do
    Req.Test.stub(Portal.Gateway, fn conn ->
      assert conn.request_path == "/catalogue"
      Req.Test.json(conn, %{"items" => items})
    end)
  end

  defp sign_in(conn, username \\ "alice") do
    user = %{
      username: username,
      email: "#{username}@example.test",
      groups: [],
      access_token: "tok"
    }

    id = Portal.SessionStore.put(user, 60)
    {init_test_session(conn, %{session_id: id}), id}
  end

  describe "index" do
    test "anonymous visitors are sent to login", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/auth/login"}}} = live(conn, ~p"/catalogue")
    end

    test "lists the entries with a link to request each", %{conn: conn} do
      stub_catalogue()
      {conn, _} = sign_in(conn)

      {:ok, view, html} = live(conn, ~p"/catalogue")
      assert html =~ "Demo resource"
      assert html =~ "Stub resource."
      assert has_element?(view, "#catalogue-demo-resource a[href='/catalogue/demo-resource']")
    end

    test "escapes catalogue text", %{conn: conn} do
      evil = put_in(@demo, ["spec", "displayName"], "<script>alert(1)</script>")
      stub_catalogue([evil])
      {conn, _} = sign_in(conn)

      {:ok, _view, html} = live(conn, ~p"/catalogue")
      refute html =~ "<script>alert(1)"
      assert html =~ "&lt;script&gt;"
    end

    test "an empty catalogue says so", %{conn: conn} do
      stub_catalogue([])
      {conn, _} = sign_in(conn)

      {:ok, view, _} = live(conn, ~p"/catalogue")
      assert has_element?(view, "#catalogue-empty")
    end

    test "an unavailable gateway shows an error instead of crashing", %{conn: conn} do
      Req.Test.stub(Portal.Gateway, fn conn -> Plug.Conn.send_resp(conn, 500, "boom") end)
      {conn, _} = sign_in(conn)

      {:ok, view, _} = live(conn, ~p"/catalogue")
      assert has_element?(view, "#catalogue-error")
    end
  end

  describe "request form" do
    test "renders a field per schema property", %{conn: conn} do
      stub_catalogue()
      {conn, _} = sign_in(conn)

      {:ok, view, html} = live(conn, ~p"/catalogue/demo-resource")
      assert html =~ "Demo resource"
      assert has_element?(view, "#request-form input[name='params[message]']")
    end

    test "an unknown resource type goes back to the catalogue", %{conn: conn} do
      stub_catalogue()
      {conn, _} = sign_in(conn)

      assert {:error, {:live_redirect, %{to: "/catalogue"}}} = live(conn, ~p"/catalogue/nope")
    end

    test "validates as you type", %{conn: conn} do
      stub_catalogue()
      {conn, _} = sign_in(conn)
      {:ok, view, _} = live(conn, ~p"/catalogue/demo-resource")

      html = view |> form("#request-form", params: %{message: ""}) |> render_change()
      assert html =~ "is required"
    end

    test "submitting an invalid form does not call the gateway", %{conn: conn} do
      Req.Test.stub(Portal.Gateway, fn conn ->
        case conn.method do
          "GET" -> Req.Test.json(conn, %{"items" => [@demo]})
          "POST" -> flunk("must not POST an invalid request")
        end
      end)

      {conn, _} = sign_in(conn)
      {:ok, view, _} = live(conn, ~p"/catalogue/demo-resource")

      html = view |> form("#request-form", params: %{message: ""}) |> render_submit()
      assert html =~ "is required"
    end

    test "submits as the user with the resolved approvers", %{conn: conn} do
      test_pid = self()

      Req.Test.stub(Portal.Gateway, fn conn ->
        case conn.method do
          "GET" ->
            Req.Test.json(conn, %{"items" => [@demo]})

          "POST" ->
            {:ok, body, conn} = Plug.Conn.read_body(conn)

            send(
              test_pid,
              {:posted, Plug.Conn.get_req_header(conn, "x-user-token"), Jason.decode!(body)}
            )

            conn
            |> Plug.Conn.put_status(201)
            |> Req.Test.json(%{"metadata" => %{"name" => "demo-resource-abc"}})
        end
      end)

      {conn, _} = sign_in(conn, "alice")
      {:ok, view, _} = live(conn, ~p"/catalogue/demo-resource")

      view |> form("#request-form", params: %{message: "hello"}) |> render_submit()

      assert_received {:posted, ["tok"], body}
      assert body["spec"]["requester"] == "alice"
      assert body["spec"]["parameters"] == %{"message" => "hello"}
      assert [%{"resolvedGroups" => ["approvers-a"]}] = body["spec"]["approvalStages"]
      assert_redirect(view, "/")
    end

    test "an expired user token ends the session and sends the user to login", %{conn: conn} do
      Req.Test.stub(Portal.Gateway, fn conn ->
        case conn.method do
          "GET" -> Req.Test.json(conn, %{"items" => [@demo]})
          "POST" -> conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{"error" => "user_token"})
        end
      end)

      {conn, id} = sign_in(conn)
      {:ok, view, _} = live(conn, ~p"/catalogue/demo-resource")

      view |> form("#request-form", params: %{message: "hello"}) |> render_submit()

      assert_redirect(view, "/auth/login")
      assert :error = Portal.SessionStore.get(id)
    end

    test "a rejection from the cluster is shown to the user", %{conn: conn} do
      Req.Test.stub(Portal.Gateway, fn conn ->
        case conn.method do
          "GET" ->
            Req.Test.json(conn, %{"items" => [@demo]})

          "POST" ->
            conn
            |> Plug.Conn.put_status(422)
            |> Req.Test.json(%{"message" => "spec.requester: invalid"})
        end
      end)

      {conn, _} = sign_in(conn)
      {:ok, view, _} = live(conn, ~p"/catalogue/demo-resource")

      html = view |> form("#request-form", params: %{message: "hello"}) |> render_submit()
      assert html =~ "The cluster rejected the request: spec.requester: invalid"
    end

    test "a schema the form cannot render is reported", %{conn: conn} do
      odd =
        put_in(@demo, ["spec", "parameterSchema"], %{
          "type" => "object",
          "properties" => %{"x" => %{"type" => "array"}}
        })

      stub_catalogue([odd])
      {conn, _} = sign_in(conn)

      {:ok, view, _} = live(conn, ~p"/catalogue/demo-resource")
      assert has_element?(view, "#request-problem")
      refute has_element?(view, "#request-form")
    end
  end
end
