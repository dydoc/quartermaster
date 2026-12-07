defmodule Portal.ParameterForm do
  @moduledoc """
  Turns a catalogue `parameterSchema` (JSON Schema) into form fields, and validates
  submitted values against it.

  Only flat objects are supported: `string` (optionally `enum`, `minLength`,
  `maxLength`, `pattern`), `integer`, `number` (`minimum`, `maximum`) and `boolean`.
  Anything else (nested objects, arrays, `oneOf`, ...) makes `fields/1` return
  `{:error, {:unsupported_schema, property}}`: better to say so than render a form
  that cannot produce valid input.

  Values arrive from the browser as strings. `validate/2` casts them and returns the
  typed parameters (what goes into `spec.parameters`) or a map of `property => message`.
  Properties not in the schema are dropped. This is a convenience for the user: the
  API server and, later, the webhook remain the authority.
  """

  @type field :: %{
          name: String.t(),
          type: :string | :integer | :number | :boolean,
          label: String.t(),
          description: String.t() | nil,
          required: boolean(),
          enum: [term()] | nil,
          schema: map()
        }

  @types %{"string" => :string, "integer" => :integer, "number" => :number, "boolean" => :boolean}

  @spec fields(map() | nil) :: {:ok, [field()]} | {:error, {:unsupported_schema, String.t()}}
  def fields(nil), do: {:ok, []}

  def fields(%{"type" => "object"} = schema) do
    required = List.wrap(schema["required"])

    (schema["properties"] || %{})
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce_while({:ok, []}, fn {name, prop}, {:ok, acc} ->
      case field(name, prop, name in required) do
        {:ok, f} -> {:cont, {:ok, [f | acc]}}
        :error -> {:halt, {:error, {:unsupported_schema, name}}}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  def fields(_schema), do: {:error, {:unsupported_schema, "(root)"}}

  defp field(name, %{"type" => type} = prop, required) when is_map_key(@types, type) do
    unsupported? = Enum.any?(~w(oneOf anyOf allOf not $ref), &Map.has_key?(prop, &1))

    if unsupported? do
      :error
    else
      {:ok,
       %{
         name: name,
         type: Map.fetch!(@types, type),
         label: prop["title"] || name,
         description: prop["description"],
         required: required,
         enum: if(is_list(prop["enum"]), do: prop["enum"]),
         schema: prop
       }}
    end
  end

  defp field(_name, _prop, _required), do: :error

  @doc "Casts and validates `params` (string-keyed, from the form) against the schema."
  @spec validate(map() | nil, map()) :: {:ok, map()} | {:error, %{String.t() => String.t()}}
  def validate(schema, params) do
    with {:ok, fields} <- fields(schema) do
      {values, errors} =
        Enum.reduce(fields, {%{}, %{}}, fn f, {vals, errs} ->
          case cast(f, Map.get(params, f.name)) do
            :omit -> {vals, errs}
            {:ok, v} -> {Map.put(vals, f.name, v), errs}
            {:error, msg} -> {vals, Map.put(errs, f.name, msg)}
          end
        end)

      if errors == %{}, do: {:ok, values}, else: {:error, errors}
    else
      {:error, {:unsupported_schema, name}} ->
        {:error, %{name => "this field type is not supported yet"}}
    end
  end

  # blank input: an error if required, otherwise the property is left out
  defp cast(%{type: :boolean, required: false}, v) when v in [nil, ""], do: :omit
  defp cast(%{type: :boolean}, v) when v in [nil, "", "false"], do: {:ok, false}
  defp cast(%{type: :boolean}, "true"), do: {:ok, true}
  defp cast(%{type: :boolean}, _), do: {:error, "must be true or false"}

  defp cast(%{required: true}, v) when v in [nil, ""], do: {:error, "is required"}
  defp cast(_f, v) when v in [nil, ""], do: :omit

  defp cast(%{type: :string} = f, v) when is_binary(v) do
    with :ok <- check_enum(f, v), :ok <- check_string(f.schema, v), do: {:ok, v}
  end

  defp cast(%{type: :integer} = f, v) when is_binary(v) do
    case Integer.parse(String.trim(v)) do
      {n, ""} -> with :ok <- check_enum(f, n), :ok <- check_range(f.schema, n), do: {:ok, n}
      _ -> {:error, "must be a whole number"}
    end
  end

  defp cast(%{type: :number} = f, v) when is_binary(v) do
    case Float.parse(String.trim(v)) do
      {n, ""} -> with :ok <- check_enum(f, n), :ok <- check_range(f.schema, n), do: {:ok, n}
      _ -> {:error, "must be a number"}
    end
  end

  defp cast(_f, _v), do: {:error, "is invalid"}

  defp check_enum(%{enum: nil}, _v), do: :ok

  defp check_enum(%{enum: enum}, v),
    do: if(v in enum, do: :ok, else: {:error, "must be one of: #{Enum.join(enum, ", ")}"})

  defp check_string(schema, v) do
    len = String.length(v)

    cond do
      is_integer(schema["minLength"]) and len < schema["minLength"] ->
        {:error, "must be at least #{schema["minLength"]} characters"}

      is_integer(schema["maxLength"]) and len > schema["maxLength"] ->
        {:error, "must be at most #{schema["maxLength"]} characters"}

      is_binary(schema["pattern"]) and not pattern_ok?(schema["pattern"], v) ->
        {:error, "does not match the required format"}

      true ->
        :ok
    end
  end

  # A pattern we cannot compile is the catalogue author's problem: do not block the user.
  defp pattern_ok?(pattern, v) do
    case Regex.compile(pattern) do
      {:ok, re} -> Regex.match?(re, v)
      {:error, _} -> true
    end
  end

  defp check_range(schema, n) do
    cond do
      is_number(schema["minimum"]) and n < schema["minimum"] ->
        {:error, "must be at least #{schema["minimum"]}"}

      is_number(schema["maximum"]) and n > schema["maximum"] ->
        {:error, "must be at most #{schema["maximum"]}"}

      true ->
        :ok
    end
  end
end
