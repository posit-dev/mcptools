# mcp_connection() errors informatively for unknown servers

    Code
      mcp_connection(config = config_file)
    Condition
      Error in `mcp_connection()`:
      ! `server` must be a server name or a list configuring a server.
      i Configuration file: '<config>'.
      i Configured servers: "alpha" and "beta".
    Code
      mcp_connection("gamma", config = config_file)
    Condition
      Error in `mcp_connection()`:
      ! The configuration file has no server named "gamma".
      i Configuration file: '<config>'.
      i Configured servers: "alpha" and "beta".
    Code
      mcp_connection(1, config = config_file)
    Condition
      Error in `mcp_connection()`:
      ! `server` must be a server name or a list configuring a server.
      i Configuration file: '<config>'.
      i Configured servers: "alpha" and "beta".
    Code
      mcp_connection("alpha", config = empty_file)
    Condition
      Error in `mcp_connection()`:
      ! The configuration file has no server named "alpha".
      i Configuration file: '<config>'.
      i The file configures no servers.

# connecting gets server details without listing anything

    Code
      conn$info <- list()
    Condition
      Error:
      ! info is read-only.

# `ignore_tools` applies to tools but not to raw requests

    Code
      conn$.__enclos_env__$private$call_tool("drop_me", list())
    Condition
      Error in `conn$.__enclos_env__$private$call_tool()`:
      ! MCP tool is ignored and cannot be called: "drop_me".

# prompts are listed and fetched as turns

    Code
      conn$prompts_get("review", "x <- 1")
    Condition
      Error in `conn$prompts_get()`:
      ! Prompt arguments in `...` must be named.

# methods check the server's capabilities, but $request() doesn't

    Code
      conn$prompts_list()
    Condition
      Error in `conn$prompts_list()`:
      ! The MCP server doesn't advertise the prompts capability, so mcptools won't send prompts/list.
      i To send it anyway, use `$request("prompts/list")`.
    Code
      conn$resources_read("file:///a.txt")
    Condition
      Error in `conn$resources_read()`:
      ! The MCP server doesn't advertise the resources capability, so mcptools won't send resources/read.
      i To send it anyway, use `$request("resources/read")`.

# closed connections refuse requests

    Code
      conn$tools_list()
    Condition
      Error in `conn$tools_list()`:
      ! This MCP connection is closed.
      i Open a new one with `mcp_connection()`.
    Code
      conn$request("tools/list")
    Condition
      Error in `conn$request()`:
      ! This MCP connection is closed.
      i Open a new one with `mcp_connection()`.
    Code
      tools[[1]]()
    Condition
      Error in `call_tool()`:
      ! This MCP connection is closed.
      i Open a new one with `mcp_connection()`.

# errors in callbacks become warnings

    Code
      mcp_client_dispatch(transport, list(jsonrpc = "2.0", method = "notifications/tools/list_changed"))
    Condition
      Warning:
      An MCP connection callback failed.
      Caused by error in `callback()`:
      ! oops

# callbacks must be functions

    Code
      mcp_connection(modern_server, on_update = "no")
    Condition
      Error in `mcp_connection()`:
      ! `on_update` must be a function or `NULL`.

# requests for input that can't be answered are errors

    Code
      ask(conn, "elicitation/create")
    Condition
      Error in `conn$request()`:
      ! The MCP server asked for input before it can respond.
      i Supply `on_elicit` to `mcp_connection()` to answer.
    Code
      ask(answering, "sampling/createMessage")
    Condition
      Error in `conn$request()`:
      ! The MCP server asked for input mcptools can't provide: sampling/createMessage.
    Code
      ask(answering, "elicitation/create")
    Condition
      Error in `conn$request()`:
      ! The MCP server asked for input more than 10 times.

# failed answers are errors, and older servers hear about them

    Code
      tool_named(conn$tools_list(), "ask")()
    Condition
      Error in `call_tool()`:
      ! `on_elicit` must return a list with an action.
      i action is one of "accept", "decline", or "cancel", and an accepted form also has named content.

# non-blocking requests time out (stdio)

    Code
      wait_for_promise(pending)
    Condition
      Error:
      ! The MCP server didn't respond within 0.3 seconds.

# closing a connection rejects requests that are waiting

    Code
      conn$request_async("tools/list")
    Condition
      Error in `conn$request_async()`:
      ! This MCP connection is closed.
      i Open a new one with `mcp_connection()`.

