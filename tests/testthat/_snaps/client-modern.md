# tools mirror `x-mcp-header` arguments into headers

    Code
      tools <- mcp_filter_header_tools(transport, tools)
    Condition
      Warning:
      Skipping MCP tool "bad_type".
      i x-mcp-header can only mark string, integer, or boolean properties, but n isn't one.
      Warning:
      Skipping MCP tool "bad_location".
      i x-mcp-header can only mark properties reached through properties alone.
      Warning:
      Skipping MCP tool "duplicate".
      i x-mcp-header values must be unique.

# modern HTTP errors show the server's message

    Code
      mcp_tool_result_as_ellmer(response)
    Condition
      Error in `mcp_tool_result_as_ellmer()`:
      ! MCP JSON-RPC request failed.
      i Code: -32020.
      i Message: Header mismatch: Mcp-Name.

# unsupported-version errors with no shared version name both lists

    Code
      mcp_transport_connect(transport)
    Condition
      Error:
      ! The MCP server doesn't support any protocol version mcptools supports.
      i Server versions: "2099-01-01".
      i mcptools versions: "2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25", and "2026-07-28".

# results that need input or have unknown types are errors

    Code
      mcp_check_result_type(list(result = list(resultType = "input_required")))
    Condition
      Error:
      ! The MCP server asked for input before it can respond.
      i mcptools can't provide input to MCP servers yet.
    Code
      mcp_check_result_type(list(result = list(resultType = "other")))
    Condition
      Error:
      ! The MCP server returned a result of unknown type "other".

