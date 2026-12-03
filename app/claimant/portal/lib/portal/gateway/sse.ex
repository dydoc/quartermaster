defmodule Portal.Gateway.SSE do
  @moduledoc "Minimal incremental parser for Server-Sent Events."

  @type event :: %{event: String.t(), data: String.t()}

  @doc """
  Feeds a chunk into the parser. Returns the complete events found and the
  unconsumed remainder, to pass back in with the next chunk.
  """
  @spec parse(String.t(), String.t()) :: {[event()], String.t()}
  def parse(buffer, chunk) do
    text = (buffer <> chunk) |> String.replace("\r\n", "\n")
    parts = String.split(text, "\n\n")
    {complete, [rest]} = Enum.split(parts, -1)

    events =
      complete
      |> Enum.map(&parse_block/1)
      |> Enum.reject(&is_nil/1)

    {events, rest}
  end

  defp parse_block(block) do
    fields =
      block
      |> String.split("\n")
      # lines starting with ":" are comments / keep-alives
      |> Enum.reject(&(&1 == "" or String.starts_with?(&1, ":")))
      |> Enum.map(fn line ->
        case String.split(line, ":", parts: 2) do
          [k, v] -> {k, String.trim_leading(v, " ")}
          [k] -> {k, ""}
        end
      end)

    data = for {"data", v} <- fields, do: v

    if data == [] do
      nil
    else
      event = Enum.find_value(fields, "message", fn {k, v} -> if k == "event", do: v end)
      %{event: event, data: Enum.join(data, "\n")}
    end
  end
end
