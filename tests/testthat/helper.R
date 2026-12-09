on_windows <- function() {
  isTRUE(Sys.info()[['sysname']] == "Windows")
}

rscript_binary <- function() {
  if (on_windows()) {
    return(file.path(R.home("bin"), "Rscript.exe"))
  }

  file.path(R.home("bin"), "Rscript")
}

local_socket_secret <- function(secret = "test-secret", env = parent.frame()) {
  old <- the$socket_secret
  withr::defer(the$socket_secret <- old, envir = env)
  the$socket_secret <- secret
  invisible(secret)
}

local_protocol_version <- function(
  protocol_version = the$protocol_version,
  env = parent.frame()
) {
  old_protocol_version <- the$protocol_version
  withr::defer(the$protocol_version <- old_protocol_version, envir = env)

  the$protocol_version <- protocol_version
  invisible(protocol_version)
}

local_http_security <- function(
  allowed_origins = character(),
  trusted_hosts = character(),
  shared_secret = NULL,
  env = parent.frame()
) {
  old_allowed_origins <- the$http_allowed_origins
  old_trusted_hosts <- the$http_trusted_hosts
  old_shared_secret <- the$http_shared_secret

  withr::defer(
    {
      the$http_allowed_origins <- old_allowed_origins
      the$http_trusted_hosts <- old_trusted_hosts
      the$http_shared_secret <- old_shared_secret
    },
    envir = env
  )

  the$http_allowed_origins <- allowed_origins
  the$http_trusted_hosts <- trusted_hosts
  the$http_shared_secret <- shared_secret

  invisible()
}

local_streamable_http_mock_server <- function(
  post_sse = FALSE,
  require_bearer = FALSE,
  bearer_token = "mock-token",
  meta = FALSE,
  get_sse = FALSE,
  env = parent.frame()
) {
  port <- httpuv::randomPort()
  log_file <- withr::local_tempfile(fileext = ".ndjson", .local_envir = env)
  config_file <- withr::local_tempfile(fileext = ".json", .local_envir = env)
  script_file <- test_path("fixtures", "streamable-http-mock-server.R")

  jsonlite::write_json(
    list(
      protocol_version = latest_legacy_protocol_version,
      session_id = "session-1",
      post_sse = post_sse,
      require_bearer = require_bearer,
      bearer_token = bearer_token,
      meta = meta,
      get_sse = get_sse
    ),
    config_file,
    auto_unbox = TRUE,
    null = "null"
  )

  process <- processx::process$new(
    command = rscript_binary(),
    args = c(script_file, as.character(port), log_file, config_file),
    stdout = "|",
    stderr = "|"
  )
  withr::defer(process$kill(), envir = env)

  wait_for_streamable_http_mock_server(process, port)

  structure(
    list(
      url = sprintf("http://127.0.0.1:%d/mcp", port),
      process = process,
      log_file = log_file,
      requests = function() streamable_http_mock_server_requests(log_file)
    ),
    class = "streamable_http_mock_server"
  )
}

wait_for_streamable_http_mock_server <- function(process, port) {
  url <- sprintf("http://127.0.0.1:%d/health", port)
  deadline <- Sys.time() + 5

  repeat {
    if (!process$is_alive()) {
      cli::cli_abort(c(
        "Streamable HTTP mock server failed to start.",
        i = "stdout: {process$read_all_output()}",
        i = "stderr: {process$read_all_error()}"
      ))
    }

    resp <- tryCatch(
      httr2::request(url) |>
        httr2::req_timeout(1) |>
        httr2::req_perform(),
      error = function(err) NULL
    )
    if (!is.null(resp) && identical(httr2::resp_status(resp), 204L)) {
      return(invisible(process))
    }

    if (Sys.time() > deadline) {
      cli::cli_abort("Timed out waiting for Streamable HTTP mock server.")
    }

    Sys.sleep(0.05)
  }
}

streamable_http_mock_server_requests <- function(log_file) {
  if (!file.exists(log_file)) {
    return(list())
  }

  lines <- readLines(log_file, warn = FALSE)
  lapply(lines, jsonlite::parse_json, simplifyVector = FALSE)
}

local_stdio_mock_transport <- function(timeout = NULL, env = parent.frame()) {
  transport <- mcp_transport_stdio(list(
    command = rscript_binary(),
    args = c("--vanilla", test_path("fixtures", "stdio-mock-server.R")),
    timeout = timeout
  ))
  withr::defer(mcp_transport_stdio_close(transport), envir = env)
  transport
}

stdio_mock_request <- function(id, ...) {
  list(jsonrpc = "2.0", id = id, method = "test", params = list(...))
}

# An R expression that loads mcptools in a subprocess: the source under
# `devtools::test()`, or the installed package under `R CMD check`.
mcptools_load_expr <- function() {
  pkg_path <- find.package("mcptools")
  if (file.exists(file.path(pkg_path, "Meta", "package.rds"))) {
    return("library(mcptools)")
  }

  sprintf(
    "pkgload::load_all(%s, quiet = TRUE)",
    shQuote(normalizePath(pkg_path, winslash = "/"))
  )
}

local_echo_tools_file <- function(env = parent.frame()) {
  tool_file <- withr::local_tempfile(fileext = ".R", .local_envir = env)
  writeLines(
    c(
      "list(ellmer::tool(",
      "  function(text) paste('echo:', text),",
      "  'Echo text.',",
      "  name = 'echo',",
      "  arguments = list(text = ellmer::type_string('Text to echo.'))",
      "))"
    ),
    tool_file
  )
  # forward slashes, since the path is pasted into R code where `\` escapes
  normalizePath(tool_file, winslash = "/")
}

# Writes an mcptools config file with one server, giving the test its own
# server registry.
local_mcp_config <- function(name, server, env = parent.frame()) {
  config_file <- withr::local_tempfile(fileext = ".json", .local_envir = env)
  servers <- list()
  servers[[name]] <- server
  jsonlite::write_json(
    list(mcpServers = servers),
    config_file,
    auto_unbox = TRUE
  )

  # start from an empty registry, since `mcp_tools()` returns the tools of
  # every registered server, including those left by earlier tests
  old_servers <- the$mcp_servers
  the$mcp_servers <- list()
  withr::defer(
    {
      if (name %in% names(the$mcp_servers)) {
        try(the$mcp_servers[[name]]$connection$close())
      }
      the$mcp_servers <- old_servers
    },
    envir = env
  )

  config_file
}

connection_transport <- function(connection) {
  connection$.__enclos_env__$private$transport
}

# The transport of the connection `mcp_tools()` opened to server `name`.
registered_transport <- function(name) {
  connection_transport(the$mcp_servers[[name]]$connection)
}

wait_for_mcp_http_server <- function(process, url, timeout = 30) {
  deadline <- Sys.time() + timeout

  repeat {
    if (!process$is_alive()) {
      cli::cli_abort(c(
        "MCP HTTP server failed to start.",
        i = "stderr: {process$read_all_error()}"
      ))
    }

    resp <- tryCatch(
      httr2::request(url) |>
        httr2::req_error(is_error = function(resp) FALSE) |>
        httr2::req_timeout(1) |>
        httr2::req_perform(),
      error = function(err) NULL
    )
    if (!is.null(resp)) {
      return(invisible(process))
    }

    if (Sys.time() > deadline) {
      cli::cli_abort("Timed out waiting for the MCP HTTP server.")
    }

    Sys.sleep(0.1)
  }
}

mock_json_response <- function(req, body, status = 200L) {
  httr2::response(
    status_code = status,
    url = req$url,
    method = req$method,
    headers = list("Content-Type" = "application/json"),
    body = charToRaw(to_json(body))
  )
}

unsupported_version_response <- function(req, message, supported) {
  mock_json_response(
    req,
    jsonrpc_response(
      message$id,
      error = list(
        code = -32022,
        message = "Unsupported protocol version",
        data = list(
          supported = as.list(supported),
          requested = message$params[["_meta"]][[meta_protocol_version]]
        )
      )
    ),
    status = 400L
  )
}

# Mocks an HTTP server on the 2026-07-28 release. `handlers` maps methods to
# functions of `req` and `message` that can return a response to replace the
# default one. Returns an environment whose `requests` records each request's
# headers and body.
local_modern_http_mock <- function(
  tools = NULL,
  handlers = list(),
  capabilities = list(tools = named_list()),
  instructions = NULL,
  env = parent.frame()
) {
  seen <- new.env(parent = emptyenv())
  seen$requests <- list()
  tools <- tools %||%
    list(list(
      name = "echo",
      inputSchema = list(type = "object", properties = named_list())
    ))

  discover_result <- drop_nulls(list(
    resultType = "complete",
    supportedVersions = list(latest_modern_protocol_version),
    capabilities = capabilities,
    instructions = instructions,
    ttlMs = 0,
    cacheScope = "public"
  ))
  discover_result[["_meta"]] <- set_names(
    list(list(name = "modern", version = "1.0.0")),
    meta_server_info
  )

  httr2::local_mocked_responses(
    function(req) {
      message <- req$body$data
      seen$requests[[length(seen$requests) + 1L]] <- list(
        headers = req$headers,
        body = message
      )

      handler <- handlers[[message$method %||% ""]]
      if (!is.null(handler)) {
        resp <- handler(req, message)
        if (!is.null(resp)) {
          return(resp)
        }
      }

      if (is.null(message$id)) {
        return(httr2::response(
          status_code = 202L,
          url = req$url,
          method = req$method
        ))
      }

      result <- switch(
        message$method,
        "server/discover" = discover_result,
        # for servers that support both releases
        "initialize" = list(
          protocolVersion = "2025-11-25",
          capabilities = named_list(),
          serverInfo = list(name = "modern", version = "1.0.0")
        ),
        "tools/list" = list(
          resultType = "complete",
          tools = tools,
          ttlMs = 0,
          cacheScope = "public"
        ),
        "tools/call" = list(
          resultType = "complete",
          content = list(list(type = "text", text = "ok"))
        )
      )
      mock_json_response(req, jsonrpc_response(message$id, result))
    },
    env = env
  )

  seen
}

mock_sse_response <- function(req, messages) {
  events <- vapply(
    messages,
    function(message) paste0("data: ", to_json(message), "\n\n"),
    character(1)
  )
  httr2::response(
    status_code = 200L,
    url = req$url,
    method = req$method,
    headers = list("Content-Type" = "text/event-stream"),
    body = charToRaw(paste(events, collapse = ""))
  )
}

# A connection to the server in fixtures/stdio-features-server.R.
local_features_connection <- function(
  version = c("modern", "legacy"),
  ...,
  timeout = 10,
  env = parent.frame()
) {
  version <- match.arg(version)
  conn <- mcp_connection(
    list(
      command = rscript_binary(),
      args = c(
        "--vanilla",
        test_path("fixtures", "stdio-features-server.R"),
        version
      ),
      timeout = timeout
    ),
    ...
  )
  withr::defer(conn$close(), envir = env)
  conn
}

# Runs the later event loop until `condition()` is true.
wait_until <- function(condition, timeout = 10) {
  deadline <- Sys.time() + timeout
  while (!condition()) {
    if (Sys.time() > deadline) {
      cli::cli_abort("Timed out waiting for a condition.")
    }
    later::run_now(0.05)
  }
  invisible(TRUE)
}

tools_list_request <- function(id = 2L) {
  list(jsonrpc = "2.0", id = id, method = "tools/list")
}

tool_named <- function(tools, name) {
  tools[[which(vapply(tools, function(t) t@name, character(1)) == name)]]
}

# Runs the later event loop until `promise` settles, then returns its value or
# signals its error.
wait_for_promise <- function(promise, timeout = 10) {
  state <- new_environment(list(done = FALSE))
  promises::then(
    promise,
    function(value) {
      state$value <- value
      state$done <- TRUE
    },
    onRejected = function(error) {
      state$error <- error
      state$done <- TRUE
    }
  )
  wait_until(function() state$done, timeout = timeout)
  if (!is.null(state$error)) {
    stop(state$error)
  }
  state$value
}
