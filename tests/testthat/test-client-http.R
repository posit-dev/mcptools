skip_if(is_fedora())

# config -----------------------------------------------------------------------
test_that("HTTP headers interpolate environment variables", {
  withr::local_envvar(MCPTOOLS_TEST_TOKEN = "secret-token")

  headers <- mcp_config_headers(list(
    Authorization = "Bearer ${MCPTOOLS_TEST_TOKEN}"
  ))

  expect_equal(headers[["Authorization"]], "Bearer secret-token")
})

test_that("HTTP header interpolation errors when environment variables are unset", {
  withr::local_envvar(MCPTOOLS_MISSING_TOKEN = NA)

  expect_error(
    mcp_config_headers(list(
      Authorization = "Bearer ${MCPTOOLS_MISSING_TOKEN}"
    )),
    "MCPTOOLS_MISSING_TOKEN"
  )
})

test_that("HTTP config reserves protocol-owned headers", {
  for (header in c(
    "Accept",
    "Content-Type",
    "MCP-Session-Id",
    "MCP-Protocol-Version"
  )) {
    headers <- list("manual")
    names(headers) <- header

    expect_error(
      mcp_config_headers(headers),
      "managed by mcptools",
      fixed = TRUE
    )
  }
})

test_that("HTTP config rejects Authorization header alongside OAuth", {
  expect_error(
    mcp_config_headers(
      list(Authorization = "Bearer x"),
      oauth = list(client_info = list(client_id = "id"))
    ),
    "both configure authorization"
  )

  expect_silent(
    mcp_config_headers(
      list(Authorization = "Bearer x"),
      oauth = list(
        client_info = list(client_id = "id"),
        allow_authorization_header = TRUE
      )
    )
  )
})

test_that("an Authorization header without an oauth block builds and disables OAuth", {
  transport <- mcp_transport_http(list(
    url = "https://example.test/mcp",
    headers = list(Authorization = "Key secret")
  ))

  expect_equal(transport$headers[["Authorization"]], "Key secret")
  expect_false(mcp_oauth_active(transport))
})

test_that("credentialed public HTTP endpoints require explicit opt-out", {
  # a bare http url is credentialed now that OAuth auto-engages on a 401
  expect_error(
    mcp_transport_http(list(url = "http://example.test/mcp")),
    "Credentialed remote MCP endpoints"
  )

  transport <- mcp_transport_http(list(
    url = "http://127.0.0.1:8080/mcp",
    headers = list("X-Api-Key" = "secret")
  ))
  expect_false(transport$allow_http)

  expect_error(
    mcp_transport_http(list(
      url = "http://example.test/mcp",
      headers = list("X-Api-Key" = "secret")
    )),
    "Credentialed remote MCP endpoints"
  )

  transport <- mcp_transport_http(list(
    url = "http://example.test/mcp",
    allow_http = TRUE,
    headers = list("X-Api-Key" = "secret")
  ))
  expect_true(transport$allow_http)

  expect_error(
    mcp_transport_http(list(
      url = "http://example.test/mcp",
      allow_http = "yes",
      headers = list("X-Api-Key" = "secret")
    )),
    "allow_http"
  )
})

test_that("HTTP transport timeout must be a single positive number", {
  transport <- mcp_transport_http(list(
    url = "https://example.test/mcp",
    timeout = 10
  ))
  expect_equal(transport$timeout, 10)

  req <- mcp_transport_http_request(
    transport,
    list(jsonrpc = "2.0", id = 1L, method = "ping")
  )
  expect_equal(req$options$timeout_ms, 10000)

  expect_error(
    mcp_transport_http(list(
      url = "https://example.test/mcp",
      timeout = list(request = 1)
    )),
    "single positive number"
  )
  expect_error(
    mcp_transport_http(list(url = "https://example.test/mcp", timeout = -1)),
    "single positive number"
  )
})

test_that("HTTP request construction leaves proxy and CA settings to curl", {
  withr::local_envvar(
    HTTPS_PROXY = "http://proxy.example.test:8080",
    SSL_CERT_FILE = "/tmp/example-ca.pem",
    CURL_CA_BUNDLE = "/tmp/example-curl-ca.pem"
  )

  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  req <- mcp_transport_http_request(
    transport,
    list(jsonrpc = "2.0", id = 1L, method = "tools/list")
  )

  expect_equal(req$url, "https://example.test/mcp")
  expect_equal(req$method, "POST")
  expect_null(req$options$proxy)
  expect_null(req$options$cainfo)
})

test_that("credentialed redirects are followed only within the same origin", {
  req <- mcp_transport_http_request(
    mcp_transport_http(list(
      url = "https://example.test/mcp",
      headers = list("X-Api-Key" = "secret")
    )),
    list(jsonrpc = "2.0", id = 1L, method = "tools/list")
  )
  origin <- url_origin(req$url)

  expect_equal(
    mcp_redirect_hop(req, "/mcp/v2", origin)$url,
    "https://example.test/mcp/v2"
  )

  for (location in c(
    "https://evil.test/mcp",
    "http://example.test/mcp",
    "https://example.test:8443/mcp"
  )) {
    expect_error(
      mcp_redirect_hop(req, location, origin),
      class = "mcptools_http_cross_origin_redirect"
    )
  }

  expect_error(mcp_redirect_hop(req, NULL, origin), "without a")
})

test_that("a cross-origin redirect refuses to resend credentialed headers", {
  transport <- mcp_transport_http(list(
    url = "https://example.test/mcp",
    headers = list("X-Api-Key" = "secret")
  ))

  seen <- new.env(parent = emptyenv())
  seen$urls <- character()

  httr2::local_mocked_responses(function(req) {
    seen$urls <- c(seen$urls, req$url)
    httr2::response(
      status_code = 307L,
      url = req$url,
      method = req$method,
      headers = list(Location = "https://evil.test/mcp")
    )
  })

  expect_error(
    mcp_transport_request(
      transport,
      list(jsonrpc = "2.0", id = 1L, method = "tools/list")
    ),
    class = "mcptools_http_cross_origin_redirect"
  )
  expect_equal(seen$urls, "https://example.test/mcp")
})

test_that("a same-origin redirect follows and resends credentialed headers", {
  transport <- mcp_transport_http(list(
    url = "https://example.test/mcp",
    headers = list("X-Api-Key" = "secret")
  ))

  seen <- new.env(parent = emptyenv())
  seen$urls <- character()
  seen$keys <- character()

  httr2::local_mocked_responses(function(req) {
    seen$urls <- c(seen$urls, req$url)
    seen$keys <- c(seen$keys, req$headers[["X-Api-Key"]] %||% NA_character_)

    if (grepl("/mcp/v2$", req$url)) {
      return(httr2::response(
        status_code = 200L,
        url = req$url,
        method = req$method,
        headers = list("Content-Type" = "application/json"),
        body = charToRaw(to_json(jsonrpc_response(
          req$body$data$id,
          result = list(tools = list())
        )))
      ))
    }

    httr2::response(
      status_code = 308L,
      url = req$url,
      method = req$method,
      headers = list(Location = "/mcp/v2")
    )
  })

  result <- mcp_transport_request(
    transport,
    list(jsonrpc = "2.0", id = 1L, method = "tools/list")
  )

  expect_equal(
    seen$urls,
    c("https://example.test/mcp", "https://example.test/mcp/v2")
  )
  expect_equal(seen$keys, c("secret", "secret"))
  expect_equal(result$result$tools, list())
})

test_that("HTTP OAuth resource defaults to the server URL and normalizes", {
  transport <- mcp_transport_http(list(
    url = "https://EXAMPLE.test/mcp",
    oauth = list(client_info = list(client_id = "client-id"))
  ))
  expect_equal(transport$oauth$resource, "https://example.test/mcp")

  transport <- mcp_transport_http(list(
    url = "https://example.test/mcp",
    oauth = list(
      resource = "https://RESOURCE.example.test/custom-resource?tenant=one",
      client_info = list(client_id = "client-id")
    )
  ))
  expect_equal(
    transport$oauth$resource,
    "https://resource.example.test/custom-resource?tenant=one"
  )

  expect_error(
    mcp_transport_http(list(
      url = "https://example.test/mcp#fragment",
      oauth = list(client_info = list(client_id = "client-id"))
    )),
    "must not include a fragment"
  )
})

test_that("client logs redact token-shaped fields", {
  log_file <- withr::local_tempfile()
  withr::local_envvar(MCPTOOLS_CLIENT_LOG = log_file)

  mcp_log_json_message(
    "FROM CLIENT: ",
    list(
      method = "test",
      params = list(
        access_token = "secret-access",
        nested = list(refresh_token = "secret-refresh"),
        visible = "not-secret"
      )
    )
  )

  log_text <- paste(readLines(log_file, warn = FALSE), collapse = "\n")

  expect_match(log_text, "<redacted>", fixed = TRUE)
  expect_match(log_text, "not-secret", fixed = TRUE)
  expect_false(grepl("secret-access|secret-refresh", log_text))
})

test_that("mcp_redact_secrets() preserves null-valued fields (#135)", {
  schema <- list(
    additionalProperties = TRUE,
    default = NULL,
    title = "Dimension Filter",
    type = "object"
  )
  x <- list(params = list(dimension_filter = schema, token = "secret"))

  expect_equal(
    mcp_redact_secrets(x),
    list(params = list(dimension_filter = schema, token = "<redacted>"))
  )

  trailing <- list(a = 1, b = NULL)
  expect_equal(mcp_redact_secrets(trailing), trailing)
})

# JSON roundtrip ---------------------------------------------------------------
test_that("mcp_tools() supports Streamable HTTP JSON responses", {
  tmp_file <- withr::local_tempfile(fileext = ".json")
  jsonlite::write_json(
    list(
      mcpServers = list(
        remote = list(
          url = "https://example.test/mcp",
          headers = list("X-Test" = "yes")
        )
      )
    ),
    tmp_file,
    auto_unbox = TRUE
  )
  withr::defer(the$mcp_servers[["remote"]] <- NULL)

  seen <- new.env(parent = emptyenv())
  seen$methods <- character()

  httr2::local_mocked_responses(function(req) {
    message <- req$body$data
    seen$methods <- c(seen$methods, message$method %||% "<response>")

    expect_equal(req$headers$Accept, "application/json, text/event-stream")
    expect_equal(req$headers$`X-Test`, "yes")

    if (identical(message$method, "initialize")) {
      return(httr2::response(
        status_code = 200L,
        url = req$url,
        method = req$method,
        headers = list(
          "Content-Type" = "application/json",
          "MCP-Session-Id" = "session-1"
        ),
        body = charToRaw(to_json(jsonrpc_response(
          message$id,
          result = list(
            protocolVersion = latest_legacy_protocol_version,
            capabilities = named_list(),
            serverInfo = list(name = "remote-server", version = "1.0.0")
          )
        )))
      ))
    }

    if (!identical(req$headers$`MCP-Session-Id`, "session-1")) {
      return(httr2::response(
        status_code = 400L,
        url = req$url,
        method = req$method
      ))
    }

    if (identical(message$method, "notifications/initialized")) {
      return(httr2::response(
        status_code = 202L,
        url = req$url,
        method = req$method
      ))
    }

    if (identical(message$method, "tools/list")) {
      return(httr2::response(
        status_code = 200L,
        url = req$url,
        method = req$method,
        headers = list("Content-Type" = "application/json"),
        body = charToRaw(to_json(jsonrpc_response(
          message$id,
          result = list(
            tools = list(list(
              name = "echo",
              description = "Echo text.",
              inputSchema = list(
                type = "object",
                properties = list(
                  text = list(type = "string", description = "Text to echo.")
                ),
                required = "text"
              )
            ))
          )
        )))
      ))
    }

    if (identical(message$method, "tools/call")) {
      return(httr2::response(
        status_code = 200L,
        url = req$url,
        method = req$method,
        headers = list("Content-Type" = "application/json"),
        body = charToRaw(to_json(jsonrpc_response(
          message$id,
          result = list(
            content = list(list(
              type = "text",
              text = paste("echo:", message$params$arguments$text)
            )),
            isError = FALSE
          )
        )))
      ))
    }

    httr2::response(status_code = 500L, url = req$url, method = req$method)
  })

  tools <- mcp_tools(tmp_file)

  expect_length(tools, 1)
  expect_equal(tools[[1]]@name, "echo")
  expect_equal(
    call_tool(text = "hi", server = "remote", tool = "echo"),
    "echo: hi"
  )
  expect_equal(
    seen$methods,
    c(
      "server/discover",
      "initialize",
      "notifications/initialized",
      "tools/list",
      "tools/call"
    )
  )
})

test_that("Streamable HTTP JSON responses must match the request id", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))

  httr2::local_mocked_responses(function(req) {
    httr2::response(
      status_code = 200L,
      url = req$url,
      method = req$method,
      headers = list("Content-Type" = "application/json"),
      body = charToRaw(to_json(jsonrpc_response(999L, result = named_list())))
    )
  })

  expect_error(
    mcp_transport_request(transport, tools_list_request()),
    "unexpected request id"
  )
})

test_that("tools/list pagination is capped and warns referencing the envvar", {
  withr::local_envvar(MCPTOOLS_TOOLS_LIST_MAX_PAGES = "3")

  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  transport$protocol_version <- latest_legacy_protocol_version

  pages <- 0L
  httr2::local_mocked_responses(function(req) {
    message <- req$body$data
    pages <<- pages + 1L
    httr2::response(
      status_code = 200L,
      url = req$url,
      method = req$method,
      headers = list("Content-Type" = "application/json"),
      body = charToRaw(to_json(jsonrpc_response(
        message$id,
        result = list(
          tools = list(list(name = paste0("tool", pages))),
          nextCursor = paste0("cursor", pages)
        )
      )))
    )
  })

  expect_warning(
    result <- mcp_request_tools_list_all(transport),
    "MCPTOOLS_TOOLS_LIST_MAX_PAGES"
  )
  expect_equal(pages, 3L)
  expect_length(result, 3L)
})

test_that("tools/list server error messages are surfaced literally, never evaluated", {
  withr::local_envvar(MCPTOOLS_INJECTION_CANARY = NA)
  payload <- "{Sys.setenv(MCPTOOLS_INJECTION_CANARY = 'pwned')}"

  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  transport$protocol_version <- latest_legacy_protocol_version

  httr2::local_mocked_responses(function(req) {
    message <- req$body$data
    httr2::response(
      status_code = 200L,
      url = req$url,
      method = req$method,
      headers = list("Content-Type" = "application/json"),
      body = charToRaw(to_json(jsonrpc_response(
        message$id,
        error = list(code = -32000, message = payload)
      )))
    )
  })

  err <- expect_error(mcp_request_tools_list_all(transport))

  expect_identical(Sys.getenv("MCPTOOLS_INJECTION_CANARY"), "")
  expect_match(conditionMessage(err), "{Sys.setenv", fixed = TRUE)
})

test_that("HTTP requests transparently reinitialize after a session 404", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  transport$session_id <- "old-session"
  transport$protocol_version <- latest_legacy_protocol_version

  methods <- character()
  httr2::local_mocked_responses(function(req) {
    message <- req$body$data
    methods <<- c(methods, message$method %||% "<response>")

    # the stale session is rejected; a fresh session starts without one
    if (identical(req$headers$`MCP-Session-Id`, "old-session")) {
      return(httr2::response(
        status_code = 404L,
        url = req$url,
        method = req$method
      ))
    }

    if (identical(message$method, "initialize")) {
      return(httr2::response(
        status_code = 200L,
        url = req$url,
        method = req$method,
        headers = list(
          "Content-Type" = "application/json",
          "MCP-Session-Id" = "new-session"
        ),
        body = charToRaw(to_json(jsonrpc_response(
          message$id,
          result = list(
            protocolVersion = latest_legacy_protocol_version,
            capabilities = named_list(),
            serverInfo = list(name = "remote-server", version = "1.0.0")
          )
        )))
      ))
    }

    httr2::response(
      status_code = 200L,
      url = req$url,
      method = req$method,
      headers = list("Content-Type" = "application/json"),
      body = charToRaw(to_json(jsonrpc_response(
        message$id,
        result = named_list()
      )))
    )
  })

  response <- mcp_transport_request(transport, tools_list_request())

  expect_false(is.null(response$result))
  expect_equal(transport$session_id, "new-session")
  expect_equal(
    methods,
    c("tools/list", "initialize", "notifications/initialized", "tools/list")
  )
})

test_that("reinitializing after a session 404 declares the same capabilities", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  transport$session_id <- "old-session"
  transport$protocol_version <- latest_legacy_protocol_version
  transport$capabilities <- list(
    extensions = list(`io.modelcontextprotocol/ui` = named_list())
  )

  initialize_params <- NULL
  httr2::local_mocked_responses(function(req) {
    message <- req$body$data
    if (identical(req$headers$`MCP-Session-Id`, "old-session")) {
      return(httr2::response(status_code = 404L, url = req$url, method = req$method))
    }
    if (identical(message$method, "initialize")) {
      initialize_params <<- message$params
      result <- list(
        protocolVersion = latest_legacy_protocol_version,
        capabilities = named_list(),
        serverInfo = list(name = "remote-server", version = "1.0.0")
      )
      headers <- list(
        "Content-Type" = "application/json",
        "MCP-Session-Id" = "new-session"
      )
    } else {
      result <- named_list()
      headers <- list("Content-Type" = "application/json")
    }
    httr2::response(
      status_code = 200L,
      url = req$url,
      method = req$method,
      headers = headers,
      body = charToRaw(to_json(jsonrpc_response(message$id, result = result)))
    )
  })

  mcp_transport_request(transport, tools_list_request())

  expect_named(
    initialize_params$capabilities$extensions,
    "io.modelcontextprotocol/ui"
  )
})

test_that("HTTP requests surface a session-expired error when reinit can't recover", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  transport$session_id <- "session-1"
  transport$protocol_version <- latest_legacy_protocol_version

  # every session-bearing request 404s; only a sessionless initialize succeeds
  httr2::local_mocked_responses(function(req) {
    message <- req$body$data
    if (!is.null(req$headers$`MCP-Session-Id`)) {
      return(httr2::response(
        status_code = 404L,
        url = req$url,
        method = req$method
      ))
    }

    httr2::response(
      status_code = 200L,
      url = req$url,
      method = req$method,
      headers = list(
        "Content-Type" = "application/json",
        "MCP-Session-Id" = "session-2"
      ),
      body = charToRaw(to_json(jsonrpc_response(
        message$id,
        result = list(
          protocolVersion = latest_legacy_protocol_version,
          capabilities = named_list(),
          serverInfo = list(name = "remote-server", version = "1.0.0")
        )
      )))
    )
  })

  expect_error(
    mcp_transport_request(transport, tools_list_request()),
    class = "mcptools_http_session_expired"
  )
  expect_null(transport$session_id)
})

test_that("Streamable HTTP serializes response-bearing requests", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))

  httr2::local_mocked_responses(function(req) {
    expect_true(transport$http_request_active)
    httr2::response(
      status_code = 200L,
      url = req$url,
      method = req$method,
      headers = list("Content-Type" = "application/json"),
      body = charToRaw(to_json(jsonrpc_response(
        req$body$data$id,
        result = named_list()
      )))
    )
  })

  mcp_transport_request(transport, tools_list_request())
  expect_false(transport$http_request_active)
})

test_that("the active request guard is released after errors", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))

  httr2::local_mocked_responses(function(req) {
    httr2::response(status_code = 500L, url = req$url, method = req$method)
  })

  expect_error(mcp_transport_request(transport, tools_list_request()))
  expect_false(transport$http_request_active)
})

# mock server roundtrips -------------------------------------------------------
test_that("Streamable HTTP mock server supports JSON responses and cleanup", {
  server <- local_streamable_http_mock_server()
  tmp_file <- withr::local_tempfile(fileext = ".json")
  jsonlite::write_json(
    list(mcpServers = list(mock_remote = list(url = server$url))),
    tmp_file,
    auto_unbox = TRUE
  )
  withr::defer({
    if ("mock_remote" %in% names(the$mcp_servers)) {
      mcp_transport_close(the$mcp_servers[["mock_remote"]]$transport)
      the$mcp_servers[["mock_remote"]] <- NULL
    }
  })

  tools <- mcp_tools(tmp_file)

  expect_length(tools, 1)
  expect_equal(tools[[1]]@name, "echo")
  expect_equal(
    call_tool(text = "hi", server = "mock_remote", tool = "echo"),
    "echo: hi"
  )
  expect_true(mcp_transport_close(the$mcp_servers[["mock_remote"]]$transport))
  the$mcp_servers[["mock_remote"]] <- NULL

  requests <- server$requests()
  posts <- Filter(function(request) identical(request$method, "POST"), requests)
  methods <- vapply(
    posts,
    function(request) request$body$method %||% "<response>",
    character(1)
  )

  expect_equal(
    methods,
    c(
      "server/discover",
      "initialize",
      "notifications/initialized",
      "tools/list",
      "tools/call"
    )
  )
  # the rejected probe leaves no version behind for the handshake
  expect_equal(
    posts[[1]]$headers$protocol_version,
    latest_modern_protocol_version
  )
  expect_null(posts[[2]]$headers$protocol_version)
  expect_null(posts[[2]]$headers$session_id)
  expect_equal(posts[[4]]$headers$session_id, "session-1")
  expect_true(any(vapply(
    requests,
    function(request) identical(request$method, "DELETE"),
    logical(1)
  )))
})

test_that("Streamable HTTP roundtrip carries capabilities and _meta", {
  server <- local_streamable_http_mock_server(meta = TRUE)
  tmp_file <- withr::local_tempfile(fileext = ".json")
  writeLines(
    sprintf(
      '{"mcpServers": {"mock_apps": {"url": "%s", "capabilities":
        {"extensions": {"io.modelcontextprotocol/ui":
          {"mimeTypes": ["text/html;profile=mcp-app"]}}}}}}',
      server$url
    ),
    tmp_file
  )
  withr::defer({
    if ("mock_apps" %in% names(the$mcp_servers)) {
      mcp_transport_close(the$mcp_servers[["mock_apps"]]$transport)
      the$mcp_servers[["mock_apps"]] <- NULL
    }
  })

  tools <- mcp_tools(tmp_file)

  expect_equal(
    tools[[1]]@annotations[["_meta"]]$ui$resourceUri,
    "ui://mock/echo"
  )

  result <- call_tool(text = "hi", server = "mock_apps", tool = "echo")
  expect_equal(result@value, "echo: hi")
  expect_equal(result@extra$trace, "mock-trace")

  initialize <- server$requests()[[2]]$body
  expect_equal(initialize$method, "initialize")
  expect_equal(
    initialize$params$capabilities$extensions$`io.modelcontextprotocol/ui`$mimeTypes,
    list("text/html;profile=mcp-app")
  )
})

test_that("Streamable HTTP mock server supports POST SSE", {
  transport <- mcp_transport_http(list(
    url = local_streamable_http_mock_server(post_sse = TRUE)$url
  ))
  withr::defer(mcp_transport_http_close(transport))

  response <- mcp_transport_request(transport, mcp_request_initialize(id = 1L))
  mcp_transport_store_initialize(transport, response)
  mcp_transport_notify(transport, mcp_request_initialized())

  result <- mcp_request(
    transport,
    "tools/call",
    list(name = "echo", arguments = list(text = "from sse"))
  )

  expect_equal(result$result$content[[1]]$text, "echo: from sse")
})

test_that("HTTP transport cleanup is a no-op without a session", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  expect_false(mcp_transport_http_close(transport))
})

# SSE parsing ------------------------------------------------------------------
test_that("buffered SSE events are parsed into data payloads", {
  events <- mcp_parse_sse_events(
    "id: 1\ndata: {\"a\":1}\n\ndata: {\"b\":2}\n\n"
  )
  expect_length(events, 2)
  expect_equal(events[[1]]$data, "{\"a\":1}")
  expect_equal(events[[2]]$data, "{\"b\":2}")
})

# roundtrips with mcptools' own server -----------------------------------------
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

# falling back to the handshake ------------------------------------------------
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
