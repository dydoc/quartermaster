defmodule Portal.ParameterFormTest do
  use ExUnit.Case, async: true

  alias Portal.ParameterForm

  @demo %{
    "type" => "object",
    "required" => ["message"],
    "properties" => %{
      "message" => %{
        "type" => "string",
        "minLength" => 1,
        "maxLength" => 100,
        "description" => "Text"
      }
    }
  }

  defp schema(props, required \\ []),
    do: %{"type" => "object", "required" => required, "properties" => props}

  describe "fields/1" do
    test "describes the demo catalogue schema" do
      assert {:ok, [f]} = ParameterForm.fields(@demo)

      assert %{
               name: "message",
               type: :string,
               label: "message",
               required: true,
               description: "Text"
             } = f
    end

    test "no schema means no fields" do
      assert {:ok, []} = ParameterForm.fields(nil)
    end

    test "fields are sorted by name; title becomes the label; enum is kept" do
      props = %{
        "size" => %{"type" => "string", "enum" => ["s", "m"], "title" => "Size"},
        "count" => %{"type" => "integer"}
      }

      assert {:ok, [%{name: "count"}, %{name: "size", label: "Size", enum: ["s", "m"]}]} =
               ParameterForm.fields(schema(props))
    end

    test "nested objects, arrays and compositions are reported, not rendered" do
      for prop <- [
            %{"type" => "object"},
            %{"type" => "array"},
            %{"oneOf" => []},
            %{"type" => "string", "oneOf" => [%{}]}
          ] do
        assert {:error, {:unsupported_schema, "p"}} = ParameterForm.fields(schema(%{"p" => prop}))
      end

      assert {:error, {:unsupported_schema, "(root)"}} =
               ParameterForm.fields(%{"type" => "array"})
    end
  end

  describe "validate/2" do
    test "casts a valid demo submission" do
      assert {:ok, %{"message" => "hi"}} = ParameterForm.validate(@demo, %{"message" => "hi"})
    end

    test "required, blank or missing" do
      assert {:error, %{"message" => "is required"}} =
               ParameterForm.validate(@demo, %{"message" => ""})

      assert {:error, %{"message" => "is required"}} = ParameterForm.validate(@demo, %{})
    end

    test "string length and pattern" do
      long = String.duplicate("x", 101)

      assert {:error, %{"message" => "must be at most 100 characters"}} =
               ParameterForm.validate(@demo, %{"message" => long})

      s = schema(%{"n" => %{"type" => "string", "minLength" => 3, "pattern" => "^[a-z]+$"}})

      assert {:error, %{"n" => "must be at least 3 characters"}} =
               ParameterForm.validate(s, %{"n" => "ab"})

      assert {:error, %{"n" => "does not match the required format"}} =
               ParameterForm.validate(s, %{"n" => "ABC"})

      assert {:ok, %{"n" => "abc"}} = ParameterForm.validate(s, %{"n" => "abc"})
    end

    test "an uncompilable pattern does not block the user" do
      s = schema(%{"n" => %{"type" => "string", "pattern" => "("}})
      assert {:ok, %{"n" => "x"}} = ParameterForm.validate(s, %{"n" => "x"})
    end

    test "optional blanks are left out" do
      s = schema(%{"a" => %{"type" => "string"}, "b" => %{"type" => "integer"}})

      assert {:ok, %{}} =
               ParameterForm.validate(s, %{"a" => "", "b" => ""})
               |> then(fn {:ok, m} -> {:ok, Map.new(m)} end)

      assert {:ok, vals} = ParameterForm.validate(s, %{"a" => "", "b" => ""})
      assert vals == %{}
    end

    test "integers and numbers are cast and range-checked" do
      s =
        schema(%{
          "i" => %{"type" => "integer", "minimum" => 1, "maximum" => 5},
          "x" => %{"type" => "number"}
        })

      assert {:ok, %{"i" => 3, "x" => 1.5}} =
               ParameterForm.validate(s, %{"i" => "3", "x" => "1.5"})

      assert {:error, %{"i" => "must be a whole number"}} =
               ParameterForm.validate(s, %{"i" => "3.5"})

      assert {:error, %{"i" => "must be at least 1"}} = ParameterForm.validate(s, %{"i" => "0"})
      assert {:error, %{"i" => "must be at most 5"}} = ParameterForm.validate(s, %{"i" => "6"})
      assert {:error, %{"x" => "must be a number"}} = ParameterForm.validate(s, %{"x" => "abc"})
    end

    test "booleans: a missing checkbox is false when required, omitted otherwise" do
      req = schema(%{"b" => %{"type" => "boolean"}}, ["b"])
      opt = schema(%{"b" => %{"type" => "boolean"}})

      assert {:ok, %{"b" => true}} = ParameterForm.validate(req, %{"b" => "true"})
      assert {:ok, %{"b" => false}} = ParameterForm.validate(req, %{"b" => "false"})
      assert {:ok, %{"b" => false}} = ParameterForm.validate(req, %{})
      assert {:ok, vals} = ParameterForm.validate(opt, %{})
      assert vals == %{}
      assert {:error, %{"b" => _}} = ParameterForm.validate(req, %{"b" => "maybe"})
    end

    test "enum values are enforced" do
      s = schema(%{"size" => %{"type" => "string", "enum" => ["s", "m"]}})
      assert {:ok, %{"size" => "s"}} = ParameterForm.validate(s, %{"size" => "s"})

      assert {:error, %{"size" => "must be one of: s, m"}} =
               ParameterForm.validate(s, %{"size" => "xl"})
    end

    test "properties outside the schema are dropped" do
      assert {:ok, vals} = ParameterForm.validate(@demo, %{"message" => "hi", "admin" => "true"})
      assert vals == %{"message" => "hi"}
    end

    test "an unsupported schema is reported against its property" do
      s = schema(%{"p" => %{"type" => "array"}})
      assert {:error, %{"p" => _}} = ParameterForm.validate(s, %{})
    end
  end
end
