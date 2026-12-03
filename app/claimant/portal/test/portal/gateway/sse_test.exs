defmodule Portal.Gateway.SSETest do
  use ExUnit.Case, async: true

  alias Portal.Gateway.SSE

  test "parses a complete event" do
    assert {[%{event: "request", data: ~s({"a":1})}], ""} =
             SSE.parse("", "event: request\ndata: {\"a\":1}\n\n")
  end

  test "keeps a partial event until the rest arrives" do
    {[], rest} = SSE.parse("", "event: request\ndata: {\"a\"")
    assert {[%{event: "request", data: ~s({"a":1})}], ""} = SSE.parse(rest, ":1}\n\n")
  end

  test "multiple events in one chunk, default event name, CRLF, comments" do
    chunk = ": keep-alive\n\ndata: one\r\n\r\nevent: x\r\ndata: two\r\n\r\n"

    assert {[%{event: "message", data: "one"}, %{event: "x", data: "two"}], ""} =
             SSE.parse("", chunk)
  end

  test "joins multi-line data" do
    assert {[%{data: "a\nb"}], ""} = SSE.parse("", "data: a\ndata: b\n\n")
  end
end
