defmodule PortalWeb.CatalogueLive.Show do
  @moduledoc "The request form for one catalogue entry, built from its `parameterSchema`."
  use PortalWeb, :live_view

  require Logger

  alias Portal.{Catalogue, ParameterForm, Requests}

  @impl true
  def mount(%{"name" => name}, _session, socket) do
    with {:ok, entry} <- Catalogue.get(name),
         {:ok, fields} <- ParameterForm.fields(entry.raw["spec"]["parameterSchema"]) do
      {:ok,
       assign(socket,
         page_title: entry.display_name,
         entry: entry,
         fields: fields,
         values: %{},
         errors: %{},
         submit_error: nil,
         problem: nil
       )}
    else
      {:error, :not_found} ->
        {:ok,
         socket
         |> put_flash(:error, "That resource type does not exist.")
         |> push_navigate(to: ~p"/catalogue")}

      {:error, reason} ->
        Logger.warning("catalogue entry #{name} unusable: #{inspect(reason, limit: 3)}")

        {:ok,
         assign(socket,
           page_title: "Request",
           entry: nil,
           fields: [],
           values: %{},
           errors: %{},
           submit_error: nil,
           problem: "This resource type cannot be requested right now."
         )}
    end
  end

  @impl true
  def handle_event("validate", %{"params" => params}, socket) do
    errors =
      case ParameterForm.validate(socket.assigns.entry.raw["spec"]["parameterSchema"], params) do
        {:ok, _} -> %{}
        {:error, errors} -> errors
      end

    {:noreply, assign(socket, values: params, errors: errors, submit_error: nil)}
  end

  def handle_event("submit", %{"params" => params}, socket) do
    %{entry: entry, current_user: user} = socket.assigns
    schema = entry.raw["spec"]["parameterSchema"]

    with {:ok, parameters} <- ParameterForm.validate(schema, params),
         {:ok, request} <- Requests.build_create(entry, parameters, user) do
      case Requests.submit(request, user) do
        {:ok, _created} ->
          {:noreply,
           socket
           |> put_flash(:info, "Request submitted for approval.")
           |> push_navigate(to: ~p"/")}

        {:error, :unauthorized} ->
          Portal.SessionStore.delete(socket.assigns.session_id)

          {:noreply,
           socket
           |> put_flash(:error, "Your session expired. Please sign in again.")
           |> redirect(to: "/auth/login")}

        {:error, reason} ->
          {:noreply, assign(socket, values: params, submit_error: message(reason))}
      end
    else
      {:error, errors} when is_map(errors) ->
        {:noreply, assign(socket, values: params, errors: errors, submit_error: nil)}

      {:error, reason} ->
        Logger.warning("cannot build request: #{inspect(reason, limit: 3)}")

        {:noreply,
         assign(socket,
           values: params,
           submit_error: "This request cannot be built: its approval policy is not supported."
         )}
    end
  end

  defp message({:forbidden, body}), do: "Not allowed: " <> detail(body)
  defp message({:http, 422, body}), do: "The cluster rejected the request: " <> detail(body)
  defp message({:http, 501, _}), do: "The gateway cannot create requests yet."
  defp message({:http, status, _}), do: "The gateway answered with an error (HTTP #{status})."
  defp message(:gateway_unauthorized), do: "The portal cannot reach the gateway (token refused)."
  defp message({:transport, _}), do: "The gateway is unreachable. Try again in a moment."
  defp message(_), do: "The request could not be submitted."

  defp detail(%{"message" => msg}) when is_binary(msg), do: msg
  defp detail(_), do: "no details given"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_user={@current_user} gateway_status={@gateway_status}>
      <.link navigate={~p"/catalogue"} class="text-sm opacity-70 hover:opacity-100">
        &larr; Catalogue
      </.link>

      <p :if={@problem} id="request-problem" role="alert" class="text-error">{@problem}</p>

      <div :if={@entry} class="space-y-4">
        <div>
          <h1 class="text-2xl font-semibold">{@entry.display_name}</h1>
          <p :if={@entry.description} class="opacity-70">{@entry.description}</p>
        </div>

        <form id="request-form" phx-change="validate" phx-submit="submit" class="space-y-2">
          <.field :for={f <- @fields} field={f} value={@values[f.name]} error={@errors[f.name]} />

          <p :if={@submit_error} id="submit-error" role="alert" class="text-error">
            {@submit_error}
          </p>

          <button type="submit" class="btn btn-primary" phx-disable-with="Submitting...">
            Submit for approval
          </button>
        </form>
      </div>
    </Layouts.app>
    """
  end

  attr :field, :map, required: true
  attr :value, :any, default: nil
  attr :error, :string, default: nil

  defp field(%{field: %{type: :boolean}} = assigns) do
    ~H"""
    <.input
      type="checkbox"
      id={"param-#{@field.name}"}
      name={"params[#{@field.name}]"}
      label={label(@field)}
      value={@value}
      errors={List.wrap(@error)}
    />
    """
  end

  defp field(%{field: %{enum: enum}} = assigns) when is_list(enum) do
    assigns = assign(assigns, :options, Enum.map(enum, &to_string/1))

    ~H"""
    <.input
      type="select"
      id={"param-#{@field.name}"}
      name={"params[#{@field.name}]"}
      label={label(@field)}
      value={@value}
      options={@options}
      prompt="Choose..."
      errors={List.wrap(@error)}
    />
    """
  end

  defp field(assigns) do
    assigns =
      assign(assigns, :html_type, if(assigns.field.type == :string, do: "text", else: "number"))

    ~H"""
    <.input
      type={@html_type}
      id={"param-#{@field.name}"}
      name={"params[#{@field.name}]"}
      label={label(@field)}
      value={@value}
      step={if @field.type == :number, do: "any"}
      errors={List.wrap(@error)}
    />
    <p :if={@field.description} class="-mt-1 mb-2 text-sm opacity-70">{@field.description}</p>
    """
  end

  defp label(%{label: label, required: true}), do: label <> " *"
  defp label(%{label: label}), do: label
end
