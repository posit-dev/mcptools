skip_if(is_fedora())

# Tests for talking to servers on the 2026-07-28 release, and for falling back
# to the handshake with servers that predate it.

# roundtrips with mcptools' own server -----------------------------------------
test_that("mcp_tools() speaks the 2026-07-28 release to mcp_server() (stdio)", {
  skip_on_cran()

  server_expr <- sprintf(
    "%s; mcptools::mcp_server(tools = %s, session_tools = FALSE)",
    mcptools_load_expr(),
    shQuote(local_echo_tools_file())
  )
  config_file <- local_mcp_config(
    "modern_stdio",
    list(command = rscript_binary(), args = c("-e", server_expr))
  )

  tools <- mcp_tools(config_file)
  transport <- the$mcp_servers[["modern_stdio"]]$transport

  expect_equal(transport$protocol_version, latest_modern_protocol_version)
  expect_equal(transport$server$info$name, "R mcptools server")
  expect_named(transport$server$capabilities, "tools")
  expect_equal(tools[[1]]@name, "echo")
  expect_equal(
    call_tool(text = "hi", server = "modern_stdio", tool = "echo"),
    "echo: hi"
  )
})

test_that("mcp_tools() speaks the 2026-07-28 release to mcp_server() (http)", {
  skip_on_cran()

  port <- httpuv::randomPort()
  server <- processx::process$new(
    command = rscript_binary(),
    args = c(
      "-e",
      sprintf(
        "%s; mcptools::mcp_server(tools = %s, session_tools = FALSE, type = 'http', port = %d)",
        mcptools_load_expr(),
        shQuote(local_echo_tools_file()),
        port
      )
    ),
    stdout = "|",
    stderr = "|"
  )
  withr::defer(server$kill())
  url <- sprintf("http://127.0.0.1:%d/mcp", port)
  wait_for_mcp_http_server(server, url)

  config_file <- local_mcp_config("modern_http", list(url = url))

  tools <- mcp_tools(config_file)
  transport <- the$mcp_servers[["modern_http"]]$transport

  expect_equal(transport$protocol_version, latest_modern_protocol_version)
  expect_null(transport$session_id)
  expect_equal(tools[[1]]@name, "echo")
  expect_equal(
    call_tool(text = "hi", server = "modern_http", tool = "echo"),
    "echo: hi"
  )
})

test_that("the handshake still works with mcp_server()", {
  skip_on_cran()

  server_expr <- sprintf(
    "%s; mcptools::mcp_server(tools = %s, session_tools = FALSE)",
    mcptools_load_expr(),
    shQuote(local_echo_tools_file())
  )
  transport <- mcp_transport_stdio(list(
    command = rscript_binary(),
    args = c("-e", server_expr)
  ))
  withr::defer(mcp_transport_stdio_close(transport))

  initialize <- mcp_transport_request(
    transport,
    mcp_request_initialize(id = mcp_next_id(transport))
  )
  mcp_transport_store_initialize(transport, initialize)
  mcp_transport_notify(transport, mcp_request_initialized())
  response <- mcp_request(
    transport,
    "tools/call",
    list(name = "echo", arguments = list(text = "hi"))
  )

  expect_equal(transport$protocol_version, latest_legacy_protocol_version)
  expect_equal(response$result$content[[1]]$text, "echo: hi")
  expect_null(response$result$resultType)
})

# falling back to the handshake ------------------------------------------------
test_that("mcp_tools() falls back to the handshake with older stdio servers", {
  skip_on_cran()

  for (mode in c("method-not-found", "invalid-params", "silent")) {
    config_file <- local_mcp_config(
      "legacy_stdio",
      list(
        command = rscript_binary(),
        args = c(
          "--vanilla",
          test_path("fixtures", "stdio-legacy-server.R"),
          mode
        ),
        timeout = 2
      )
    )

    tools <- mcp_tools(config_file)
    transport <- the$mcp_servers[["legacy_stdio"]]$transport

    expect_equal(transport$protocol_version, "2025-11-25")
    expect_equal(transport$server$info$name, "legacy")
    expect_equal(tools[[1]]@name, "echo")
    # requests to older servers carry no `_meta`
    expect_equal(
      call_tool(text = "hi", server = "legacy_stdio", tool = "echo"),
      "echo: hi"
    )
  }
})

test_that("mcp_tools() falls back to the handshake with older HTTP servers", {
  for (case in c("200-jsonrpc", "400-jsonrpc", "400", "404")) {
    transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
    methods <- character()

    httr2::local_mocked_responses(function(req) {
      message <- req$body$data
      methods <<- c(methods, message$method)

      if (identical(message$method, "server/discover")) {
        # older servers reply with a JSON-RPC error, or with a bare 4xx
        status <- as.integer(substr(case, 1, 3))
        body <- if (case == "200-jsonrpc") {
          jsonrpc_response(
            message$id,
            error = list(code = -32601, message = "Method not found")
          )
        } else if (case == "400-jsonrpc") {
          list(
            jsonrpc = "2.0",
            id = NULL,
            error = list(code = -32000, message = "Bad Request: No session ID")
          )
        } else {
          list(error = "Bad Request: no session")
        }
        return(mock_json_response(req, body, status = status))
      }

      if (identical(message$method, "initialize")) {
        return(mock_json_response(
          req,
          jsonrpc_response(
            message$id,
            result = list(
              protocolVersion = "2025-11-25",
              capabilities = named_list(),
              serverInfo = list(name = "legacy", version = "1.0.0")
            )
          )
        ))
      }

      httr2::response(status_code = 202L, url = req$url, method = req$method)
    })

    mcp_transport_connect(transport)

    expect_equal(transport$protocol_version, "2025-11-25")
    expect_equal(
      methods,
      c("server/discover", "initialize", "notifications/initialized")
    )
  }
})

# talking to modern HTTP servers -----------------------------------------------
test_that("requests to modern HTTP servers carry `_meta` and headers", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  transport$capabilities <- list(
    extensions = list(`io.modelcontextprotocol/ui` = named_list())
  )
  seen <- local_modern_http_mock()

  mcp_transport_connect(transport)
  mcp_request(transport, "tools/call", list(name = "echo", arguments = list()))

  expect_equal(transport$protocol_version, latest_modern_protocol_version)
  expect_equal(transport$server$info$name, "modern")

  call <- seen$requests[[2]]
  meta <- call$body$params[["_meta"]]
  expect_equal(meta[[meta_protocol_version]], latest_modern_protocol_version)
  expect_named(
    meta[[meta_client_capabilities]]$extensions,
    "io.modelcontextprotocol/ui"
  )
  expect_equal(meta[[meta_client_info]]$name, "mcptools")

  expect_equal(
    call$headers[["MCP-Protocol-Version"]],
    latest_modern_protocol_version
  )
  expect_equal(call$headers[["Mcp-Method"]], "tools/call")
  expect_equal(call$headers[["Mcp-Name"]], "echo")
  expect_null(call$headers[["MCP-Session-Id"]])

  # closing the transport sends nothing, since there's no session to end
  expect_false(mcp_transport_close(transport))
  expect_length(seen$requests, 2)
})

test_that("tools mirror `x-mcp-header` arguments into headers", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  seen <- local_modern_http_mock(
    tools = list(
      list(
        name = "query",
        inputSchema = list(
          type = "object",
          properties = list(
            region = list(type = "string", `x-mcp-header` = "Region"),
            options = list(
              type = "object",
              properties = list(
                dry_run = list(type = "boolean", `x-mcp-header` = "Dry-Run")
              )
            ),
            sql = list(type = "string")
          )
        )
      ),
      list(
        name = "bad_type",
        inputSchema = list(
          type = "object",
          properties = list(n = list(type = "number", `x-mcp-header` = "N"))
        )
      ),
      list(
        name = "bad_location",
        inputSchema = list(
          type = "object",
          properties = list(
            items = list(
              type = "array",
              items = list(type = "string", `x-mcp-header` = "Item")
            )
          )
        )
      ),
      list(
        name = "duplicate",
        inputSchema = list(
          type = "object",
          properties = list(
            a = list(type = "string", `x-mcp-header` = "Name"),
            b = list(type = "string", `x-mcp-header` = "name")
          )
        )
      )
    )
  )

  mcp_transport_connect(transport)
  tools <- mcp_request_tools_list_all(transport)
  expect_snapshot(tools <- mcp_filter_header_tools(transport, tools))
  expect_equal(vapply(tools, function(t) t$name, character(1)), "query")

  mcp_request(
    transport,
    "tools/call",
    list(
      name = "query",
      arguments = list(
        region = "\u00e9u-west",
        options = list(dry_run = TRUE),
        sql = "SELECT 1"
      )
    )
  )
  headers <- seen$requests[[3]]$headers
  expect_equal(
    headers[["Mcp-Param-Region"]],
    encode_header_value("\u00e9u-west")
  )
  expect_equal(headers[["Mcp-Param-Dry-Run"]], "true")

  # arguments that aren't supplied get no header
  mcp_request(
    transport,
    "tools/call",
    list(name = "query", arguments = list(sql = "x"))
  )
  expect_null(seen$requests[[4]]$headers[["Mcp-Param-Region"]])
})

test_that("modern HTTP errors show the server's message", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  header_mismatch <- function(req, message) {
    mock_json_response(
      req,
      jsonrpc_response(
        message$id,
        error = list(code = -32020, message = "Header mismatch: Mcp-Name")
      ),
      status = 400L
    )
  }
  local_modern_http_mock(handlers = list("tools/call" = header_mismatch))
  mcp_transport_connect(transport)

  response <- mcp_request(transport, "tools/call", list(name = "echo"))

  expect_snapshot(mcp_tool_result_as_ellmer(response), error = TRUE)
})

test_that("a modern server's unsupported-version error triggers a retry", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  discovers <- 0L
  discover <- function(req, message) {
    discovers <<- discovers + 1L
    if (discovers > 1L) {
      return(NULL)
    }
    unsupported_version_response(
      req,
      message,
      c(latest_modern_protocol_version, "2025-11-25")
    )
  }
  local_modern_http_mock(handlers = list("server/discover" = discover))

  mcp_transport_connect(transport)

  expect_equal(discovers, 2L)
  expect_equal(transport$protocol_version, latest_modern_protocol_version)
})

test_that("unsupported-version errors fall back to a shared older version", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  discover <- function(req, message) {
    unsupported_version_response(req, message, c("2099-01-01", "2025-11-25"))
  }
  local_modern_http_mock(handlers = list("server/discover" = discover))

  mcp_transport_connect(transport)

  expect_equal(transport$protocol_version, "2025-11-25")
})

test_that("unsupported-version errors with no shared version name both lists", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  discover <- function(req, message) {
    unsupported_version_response(req, message, "2099-01-01")
  }
  local_modern_http_mock(handlers = list("server/discover" = discover))

  expect_snapshot(mcp_transport_connect(transport), error = TRUE)
})

test_that("discover results listing only older versions fall back", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  discover <- function(req, message) {
    mock_json_response(
      req,
      jsonrpc_response(
        message$id,
        result = list(
          supportedVersions = list("2025-11-25"),
          capabilities = named_list()
        )
      )
    )
  }
  local_modern_http_mock(handlers = list("server/discover" = discover))

  mcp_transport_connect(transport)

  expect_equal(transport$protocol_version, "2025-11-25")
})

test_that("an unsupported-version reply to the handshake triggers a new probe", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  discovers <- 0L
  # the first probe gets no usable reply, as when a slow server misses it
  discover <- function(req, message) {
    discovers <<- discovers + 1L
    if (discovers == 1L) {
      return(httr2::response(status_code = 400L, url = req$url, method = req$method))
    }
    NULL
  }
  initialize <- function(req, message) {
    unsupported_version_response(req, message, latest_modern_protocol_version)
  }
  seen <- local_modern_http_mock(handlers = list(
    "server/discover" = discover,
    "initialize" = initialize
  ))

  mcp_transport_connect(transport)

  expect_equal(transport$protocol_version, latest_modern_protocol_version)
  expect_equal(
    vapply(seen$requests, function(r) r$body$method, character(1)),
    c("server/discover", "initialize", "server/discover")
  )
})

test_that("results that need input or have unknown types are errors", {
  expect_snapshot(error = TRUE, {
    mcp_check_result_type(list(result = list(resultType = "input_required")))
    mcp_check_result_type(list(result = list(resultType = "other")))
  })
  expect_no_error(mcp_check_result_type(list(
    result = list(resultType = "complete")
  )))
  expect_no_error(mcp_check_result_type(list(result = list())))
})

test_that("interrupting a modern HTTP request sends no cancellation", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  transport$protocol_version <- latest_modern_protocol_version
  expect_false(mcp_transport_cancel(transport, list(id = 1L)))

  stdio <- local_stdio_mock_transport()
  stdio$protocol_version <- latest_modern_protocol_version
  expect_true(mcp_transport_cancel(stdio, list(id = 1L)))
})

test_that("tool results drop the server's self-identification from `_meta`", {
  meta <- list()
  meta[[meta_server_info]] <- list(name = "modern", version = "1.0.0")
  response <- list(
    result = list(
      content = list(list(type = "text", text = "hi")),
      `_meta` = meta
    )
  )

  expect_equal(mcp_tool_result_as_ellmer(response), "hi")
})

test_that("input schemas that use `$ref` convert to ellmer types", {
  tool <- list(
    inputSchema = list(
      type = "object",
      properties = list(
        location = list(`$ref` = "#/$defs/Location"),
        units = list(type = "string")
      ),
      `$defs` = list(
        Location = list(
          type = "object",
          properties = list(city = list(type = "string"))
        )
      )
    )
  )

  types <- as_ellmer_types(tool)

  expect_named(types, c("location", "units"))
  expect_equal(
    types$location@json[["$defs"]]$Location$properties$city$type,
    "string"
  )
  expect_null(types$units@json[["$defs"]])
})

test_that("server errors during the HTTP probe aren't taken as an older server", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  unavailable <- function(req, message) {
    mock_json_response(
      req,
      list(error = list(code = 503, message = "Service unavailable")),
      status = 503L
    )
  }
  seen <- local_modern_http_mock(handlers = list("server/discover" = unavailable))

  expect_error(mcp_transport_connect(transport), "Status: 503")
  expect_length(seen$requests, 1)
})

test_that("empty `x-mcp-header` values and names are still sent", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  seen <- local_modern_http_mock(tools = list(list(
    name = "query",
    inputSchema = list(
      type = "object",
      properties = list(
        region = list(type = c("string", "null"), `x-mcp-header` = "Region")
      )
    )
  )))
  mcp_transport_connect(transport)
  tools <- mcp_filter_header_tools(transport, mcp_request_tools_list_all(transport))
  expect_length(tools, 1)

  mcp_request(
    transport,
    "tools/call",
    list(name = "query", arguments = list(region = ""))
  )

  expect_equal(seen$requests[[3]]$headers[["Mcp-Param-Region"]], "=?base64??=")
})
