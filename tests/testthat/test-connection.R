modern_server <- list(url = "https://example.test/mcp")

result_handler <- function(result) {
  function(req, message) {
    mock_json_response(req, jsonrpc_response(message$id, result))
  }
}

methods_sent <- function(seen) {
  vapply(seen$requests, function(r) r$body$method %||% "", character(1))
}

test_that("mcp_connection() errors informatively for unknown servers", {
  config_file <- withr::local_tempfile(fileext = ".json")
  jsonlite::write_json(
    list(
      mcpServers = list(
        alpha = list(command = "alpha"),
        beta = list(url = "https://example.test/mcp")
      )
    ),
    config_file,
    auto_unbox = TRUE
  )
  empty_file <- withr::local_tempfile(fileext = ".json")
  writeLines('{"mcpServers": {}}', empty_file)

  expect_snapshot(
    error = TRUE,
    {
      mcp_connection(config = config_file)
      mcp_connection("gamma", config = config_file)
      mcp_connection(1, config = config_file)
      mcp_connection("alpha", config = empty_file)
    },
    transform = function(x) {
      x <- gsub(config_file, "<config>", x, fixed = TRUE)
      gsub(empty_file, "<config>", x, fixed = TRUE)
    }
  )
})

test_that("connecting gets server details without listing anything", {
  seen <- local_modern_http_mock(instructions = "Use the echo tool.")

  conn <- mcp_connection(modern_server)

  expect_equal(conn$name, "modern")
  expect_equal(conn$info$name, "modern")
  expect_named(conn$capabilities, "tools")
  expect_equal(conn$instructions, "Use the echo tool.")
  expect_equal(methods_sent(seen), "server/discover")
  expect_snapshot(conn$info <- list(), error = TRUE)
})

test_that("$tools_list() returns ellmer tools that call the server", {
  seen <- local_modern_http_mock(
    tools = list(list(
      name = "echo",
      annotations = list(readOnlyHint = TRUE),
      inputSchema = list(
        type = "object",
        properties = list(text = list(type = "string"))
      )
    )),
    handlers = list("tools/call" = function(req, message) {
      text <- paste("echo:", message$params$arguments$text)
      result <- list(content = list(list(type = "text", text = text)))
      mock_json_response(req, jsonrpc_response(message$id, result))
    })
  )
  conn <- mcp_connection(modern_server)

  tools <- conn$tools_list()

  expect_length(tools, 1)
  expect_equal(tools[[1]]@annotations$mcp_server, "modern")
  expect_true(tools[[1]]@annotations$read_only_hint)
  expect_equal(tools[[1]](text = "hi"), "echo: hi")
})

test_that("`ignore_tools` applies to tools but not to raw requests", {
  local_modern_http_mock(
    tools = list(
      list(name = "keep", inputSchema = list(type = "object")),
      list(name = "drop_me", inputSchema = list(type = "object"))
    )
  )
  conn <- mcp_connection(c(modern_server, list(ignore_tools = "drop_*")))

  tools <- conn$tools_list()
  expect_equal(vapply(tools, function(t) t@name, character(1)), "keep")
  expect_snapshot(
    conn$.__enclos_env__$private$call_tool("drop_me", list()),
    error = TRUE
  )

  listed <- conn$request("tools/list")$tools
  expect_equal(
    vapply(listed, function(t) t$name, character(1)),
    c("keep", "drop_me")
  )
  called <- conn$request("tools/call", list(name = "drop_me"))
  expect_equal(called$content[[1]]$text, "ok")
})

test_that("resources are listed and read", {
  page <- function(req, message) {
    if (is.null(message$params$cursor)) {
      result <- list(
        resources = list(list(uri = "file:///a.txt", name = "a")),
        nextCursor = "2"
      )
    } else {
      result <- list(resources = list(list(uri = "file:///b.png", name = "b")))
    }
    mock_json_response(req, jsonrpc_response(message$id, result))
  }
  local_modern_http_mock(
    capabilities = list(resources = named_list()),
    handlers = list(
      "resources/list" = page,
      "resources/templates/list" = result_handler(list(
        resourceTemplates = list(list(
          uriTemplate = "repos/{owner}/{repo}",
          name = "repo"
        ))
      )),
      "resources/read" = result_handler(list(
        contents = list(
          list(uri = "file:///a.txt", mimeType = "text/plain", text = "hello"),
          list(uri = "file:///b.png", mimeType = "image/png", blob = "abc"),
          list(
            uri = "file:///c.bin",
            mimeType = "application/zip",
            blob = "xyz"
          )
        )
      ))
    )
  )
  conn <- mcp_connection(modern_server)

  resources <- conn$resources_list()
  expect_equal(
    vapply(resources, function(r) r$uri, character(1)),
    c("file:///a.txt", "file:///b.png")
  )
  expect_equal(
    conn$resources_templates_list()[[1]]$uriTemplate,
    "repos/{owner}/{repo}"
  )

  contents <- conn$resources_read("file:///a.txt")
  expect_s3_class(contents[[1]], "ellmer::ContentText")
  expect_equal(contents[[1]]@text, "hello")
  expect_s3_class(contents[[2]], "ellmer::ContentImageInline")
  expect_equal(contents[[2]]@data, "abc")
  expect_match(contents[[3]]@text, "application/zip", fixed = TRUE)
})

test_that("prompts are listed and fetched as turns", {
  seen <- local_modern_http_mock(
    capabilities = list(prompts = named_list()),
    handlers = list(
      "prompts/list" = result_handler(list(
        prompts = list(list(name = "review"))
      )),
      "prompts/get" = result_handler(list(
        messages = list(
          list(
            role = "user",
            content = list(type = "text", text = "Review this code.")
          ),
          list(
            role = "assistant",
            content = list(type = "text", text = "Sure.")
          )
        )
      ))
    )
  )
  conn <- mcp_connection(modern_server)

  expect_equal(conn$prompts_list()[[1]]$name, "review")

  turns <- conn$prompts_get("review", code = "x <- 1")
  expect_length(turns, 2)
  expect_equal(turns[[1]]@role, "user")
  expect_equal(turns[[1]]@contents[[1]]@text, "Review this code.")
  expect_equal(turns[[2]]@role, "assistant")

  get <- seen$requests[[length(seen$requests)]]$body
  expect_equal(get$params$name, "review")
  expect_equal(get$params$arguments, list(code = "x <- 1"))

  expect_snapshot(conn$prompts_get("review", "x <- 1"), error = TRUE)
})

test_that("methods check the server's capabilities, but $request() doesn't", {
  seen <- local_modern_http_mock(
    handlers = list("prompts/list" = result_handler(list(prompts = list())))
  )
  conn <- mcp_connection(modern_server)

  expect_snapshot(error = TRUE, {
    conn$prompts_list()
    conn$resources_read("file:///a.txt")
  })
  expect_equal(methods_sent(seen), "server/discover")

  expect_equal(conn$request("prompts/list"), list(prompts = list()))
})

test_that("$request() raises the server's errors", {
  local_modern_http_mock(
    handlers = list("completion/complete" = function(req, message) {
      mock_json_response(
        req,
        jsonrpc_response(
          message$id,
          error = list(code = -32601, message = "Method not found")
        )
      )
    })
  )
  conn <- mcp_connection(modern_server)

  expect_error(
    conn$request("completion/complete", list()),
    class = "mcptools_jsonrpc_error"
  )
})

test_that("closed connections refuse requests", {
  local_modern_http_mock()
  conn <- mcp_connection(modern_server)
  tools <- conn$tools_list()

  expect_true(conn$close())
  expect_false(conn$close())
  expect_snapshot(error = TRUE, {
    conn$tools_list()
    conn$request("tools/list")
    tools[[1]]()
  })
})

test_that("mcp_tools() leaves connections opened by callers alone", {
  local_modern_http_mock()
  config_file <- local_mcp_config("modern", modern_server)
  conn <- mcp_connection("modern", config = config_file)

  mcp_tools(config_file)
  mcp_tools(config_file)

  expect_length(conn$tools_list(), 1)
})

test_that("tools from earlier mcp_tools() calls use its latest connection", {
  local_modern_http_mock()
  config_file <- local_mcp_config("modern", modern_server)

  old_tools <- mcp_tools(config_file)
  old_connection <- the$mcp_servers$modern$connection
  mcp_tools(config_file)

  expect_false(identical(the$mcp_servers$modern$connection, old_connection))
  expect_equal(old_tools[[1]](), "ok")
})

test_that("mcp_tools() skips servers without the tools capability", {
  seen <- local_modern_http_mock(capabilities = list(prompts = named_list()))
  config_file <- local_mcp_config("modern", modern_server)

  expect_equal(mcp_tools(config_file), list())
  expect_equal(methods_sent(seen), "server/discover")
})

test_that("mcp_connection() works with mcp_server() (stdio)", {
  skip_on_cran()

  server_expr <- sprintf(
    "%s; mcptools::mcp_server(tools = %s, session_tools = FALSE)",
    mcptools_load_expr(),
    shQuote(local_echo_tools_file())
  )
  conn <- mcp_connection(list(
    command = rscript_binary(),
    args = c("-e", server_expr)
  ))
  withr::defer(conn$close())

  expect_equal(conn$name, "R mcptools server")
  tools <- conn$tools_list()
  expect_equal(tools[[1]](text = "hi"), "echo: hi")

  process <- connection_transport(conn)$process
  conn$close()
  expect_false(process$is_alive())
})

# progress and updates ---------------------------------------------------------
test_that("progress reports reach `on_progress` (stdio)", {
  skip_on_cran()

  for (version in c("modern", "legacy")) {
    progress <- list()
    conn <- local_features_connection(
      version,
      on_progress = function(p) progress[[length(progress) + 1]] <<- p
    )

    tools <- conn$tools_list()
    expect_equal(tools[[1]](), "done")

    expect_length(progress, 2)
    expect_equal(progress[[1]][c("progress", "total")], list(progress = 1L, total = 2L))
    expect_equal(progress[[2]]$message, "almost")
    expect_equal(progress[[2]]$request$method, "tools/call")
    expect_equal(progress[[2]]$request$params$name, "slow")
  }
})

test_that("changes reach `on_update` in the background (stdio)", {
  skip_on_cran()

  for (version in c("modern", "legacy")) {
    updates <- list()
    conn <- local_features_connection(
      version,
      on_update = function(u) updates[[length(updates) + 1]] <<- u
    )
    transport <- connection_transport(conn)
    if (version == "modern") {
      wait_until(function() !is.null(transport$listen$acknowledged))
      expect_equal(transport$listen$acknowledged, list(toolsListChanged = TRUE))
    }

    conn$request("tools/call", list(name = "change", arguments = list(delay = 0.2)))
    expect_length(updates, 0)
    wait_until(function() length(updates) == 1)

    expect_equal(updates[[1]]$method, "notifications/tools/list_changed")
  }
})

test_that("modern HTTP servers send changes on a `subscriptions/listen` stream", {
  updates <- list()
  seen <- local_modern_http_mock(
    capabilities = list(
      tools = list(listChanged = TRUE),
      prompts = named_list()
    ),
    handlers = list("subscriptions/listen" = function(req, message) {
      meta <- set_names(list(message$id), meta_subscription_id)
      mock_sse_response(req, list(
        list(
          jsonrpc = "2.0",
          method = "notifications/subscriptions/acknowledged",
          params = list(`_meta` = meta, notifications = message$params$notifications)
        ),
        list(
          jsonrpc = "2.0",
          method = "notifications/tools/list_changed",
          params = list(`_meta` = meta)
        )
      ))
    })
  )

  conn <- mcp_connection(
    modern_server,
    on_update = function(u) updates[[length(updates) + 1]] <<- u
  )
  wait_until(function() length(updates) == 1)

  expect_equal(
    updates[[1]],
    list(method = "notifications/tools/list_changed", params = named_list())
  )
  listen <- seen$requests[[2]]
  expect_equal(listen$body$method, "subscriptions/listen")
  expect_equal(listen$body$params$notifications, list(toolsListChanged = TRUE))
  expect_equal(listen$headers[["Mcp-Method"]], "subscriptions/listen")
})

test_that("older HTTP servers send changes on a GET stream", {
  updates <- list()
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  transport$protocol_version <- latest_legacy_protocol_version
  transport$session_id <- "session-1"
  transport$server <- list(capabilities = list(prompts = list(listChanged = TRUE)))
  transport$callbacks$on_update <- function(u) updates[[length(updates) + 1]] <<- u

  httr2::local_mocked_responses(function(req) {
    expect_equal(req$method, "GET")
    expect_equal(req$headers[["MCP-Session-Id"]], "session-1")
    mock_sse_response(req, list(
      list(jsonrpc = "2.0", method = "notifications/prompts/list_changed")
    ))
  })

  mcp_client_listen(transport)
  wait_until(function() length(updates) == 1)

  expect_equal(updates[[1]]$method, "notifications/prompts/list_changed")
  expect_null(transport$listen)
})

test_that("changes arrive over a real HTTP stream", {
  skip_on_cran()
  server <- local_streamable_http_mock_server(get_sse = TRUE)
  updates <- list()

  conn <- mcp_connection(
    list(url = server$url),
    on_update = function(u) updates[[length(updates) + 1]] <<- u
  )
  withr::defer(conn$close())
  wait_until(function() length(updates) == 1)

  expect_equal(updates[[1]]$method, "notifications/tools/list_changed")
  get <- Filter(function(r) identical(r$method, "GET"), server$requests())
  expect_equal(get[[1]]$headers$session_id, "session-1")
  expect_equal(get[[1]]$headers$accept, "text/event-stream")
})

test_that("progress reports on HTTP response streams reach `on_progress`", {
  progress <- list()
  local_modern_http_mock(
    handlers = list("tools/call" = function(req, message) {
      token <- message$params[["_meta"]]$progressToken
      mock_sse_response(req, list(
        list(
          jsonrpc = "2.0",
          method = "notifications/progress",
          params = list(progressToken = token, progress = 0.5)
        ),
        jsonrpc_response(
          message$id,
          list(content = list(list(type = "text", text = "ok")))
        )
      ))
    })
  )
  conn <- mcp_connection(
    modern_server,
    on_progress = function(p) progress[[length(progress) + 1]] <<- p
  )

  expect_equal(conn$tools_list()[[1]](), "ok")
  expect_equal(progress[[1]]$progress, 0.5)
  expect_equal(progress[[1]]$request$params$name, "echo")
})

test_that("errors in callbacks become warnings", {
  transport <- new_environment(list(
    callbacks = list(on_update = function(u) stop("oops"))
  ))
  expect_snapshot(mcp_client_dispatch(
    transport,
    list(jsonrpc = "2.0", method = "notifications/tools/list_changed")
  ))
})

test_that("callbacks must be functions", {
  expect_snapshot(mcp_connection(modern_server, on_update = "no"), error = TRUE)
})

# user input -------------------------------------------------------------------
test_that("`on_elicit` answers the server's questions (stdio)", {
  skip_on_cran()

  for (version in c("modern", "legacy")) {
    requests <- list()
    conn <- local_features_connection(
      version,
      on_elicit = function(request) {
        requests[[length(requests) + 1]] <<- request
        list(action = "accept", content = list(name = "octocat"))
      }
    )

    expect_equal(tool_named(conn$tools_list(), "ask")(), "hello octocat")

    expect_length(requests, 1)
    expect_equal(requests[[1]]$mode, "form")
    expect_equal(requests[[1]]$message, "Your name?")
    expect_named(requests[[1]]$requestedSchema$properties, "name")
    expect_named(
      connection_transport(conn)$capabilities$elicitation,
      c("form", "url")
    )
  }
})

test_that("declining to answer is passed to the server (stdio)", {
  skip_on_cran()

  for (version in c("modern", "legacy")) {
    conn <- local_features_connection(
      version,
      on_elicit = function(request) list(action = "decline")
    )
    expect_equal(tool_named(conn$tools_list(), "ask")(), "decline")
  }
})

test_that("requests for input that can't be answered are errors", {
  local_modern_http_mock(
    handlers = list("tools/call" = function(req, message) {
      method <- message$params$arguments$method
      mock_json_response(req, jsonrpc_response(message$id, list(
        resultType = "input_required",
        inputRequests = list(q = list(method = method, params = named_list()))
      )))
    })
  )
  ask <- function(conn, method) {
    conn$request("tools/call", list(name = "x", arguments = list(method = method)))
  }
  conn <- mcp_connection(modern_server)
  answering <- mcp_connection(
    modern_server,
    on_elicit = function(request) list(action = "cancel")
  )

  expect_snapshot(error = TRUE, {
    ask(conn, "elicitation/create")
    ask(answering, "sampling/createMessage")
    ask(answering, "elicitation/create")
  })
})

test_that("failed answers are errors, and older servers hear about them", {
  skip_on_cran()

  conn <- local_features_connection(
    "legacy",
    on_elicit = function(request) list(action = "maybe")
  )
  expect_snapshot(tool_named(conn$tools_list(), "ask")(), error = TRUE)

  # the server got an answer, so it can still respond
  expect_equal(tool_named(conn$tools_list(), "slow")(), "done")
})

test_that("retries carry the answers and the server's state (HTTP)", {
  seen <- local_modern_http_mock(
    handlers = list("tools/call" = function(req, message) {
      if (!is.null(message$params$inputResponses)) {
        return(NULL)
      }
      mock_json_response(req, jsonrpc_response(message$id, list(
        resultType = "input_required",
        inputRequests = list(confirm = list(
          method = "elicitation/create",
          params = list(mode = "url", message = "Sign in", url = "https://x.test")
        )),
        requestState = "opaque"
      )))
    })
  )
  conn <- mcp_connection(
    modern_server,
    on_elicit = function(request) list(action = "accept")
  )

  expect_equal(conn$tools_list()[[1]](), "ok")

  calls <- Filter(
    function(r) identical(r$body$method, "tools/call"),
    seen$requests
  )
  expect_length(calls, 2)
  expect_false(identical(calls[[1]]$body$id, calls[[2]]$body$id))
  expect_equal(
    calls[[2]]$body$params$inputResponses,
    list(confirm = list(action = "accept"))
  )
  expect_equal(calls[[2]]$body$params$requestState, "opaque")
})

test_that("older HTTP servers ask for input on the response stream", {
  transport <- mcp_transport_http(list(url = "https://example.test/mcp"))
  transport$protocol_version <- latest_legacy_protocol_version
  transport$callbacks$on_elicit <- function(request) {
    list(action = "accept", content = list(ok = TRUE))
  }
  answers <- list()

  httr2::local_mocked_responses(function(req) {
    message <- req$body$data
    if (identical(message$method, "tools/call")) {
      return(mock_sse_response(req, list(
        list(
          jsonrpc = "2.0",
          id = "e1",
          method = "elicitation/create",
          params = list(message = "OK?", requestedSchema = named_list())
        ),
        jsonrpc_response(message$id, list(content = list()))
      )))
    }
    answers[[length(answers) + 1]] <<- message
    httr2::response(status_code = 202L, url = req$url, method = req$method)
  })

  mcp_request(transport, "tools/call", list(name = "x"))

  expect_equal(answers[[1]]$id, "e1")
  expect_equal(answers[[1]]$result, list(action = "accept", content = list(ok = TRUE)))
})

# non-blocking calls -----------------------------------------------------------
test_that("non-blocking requests and tools return promises (stdio)", {
  skip_on_cran()

  for (version in c("modern", "legacy")) {
    conn <- local_features_connection(version)

    result <- wait_for_promise(
      conn$request_async("tools/call", list(name = "slow"))
    )
    expect_equal(result$content[[1]]$text, "done")

    slow <- tool_named(conn$tools_list(async = TRUE), "slow")
    expect_true(promises::is.promise(slow()))
    expect_equal(wait_for_promise(slow()), "done")
  }
})

test_that("blocking requests can run while others wait (stdio)", {
  skip_on_cran()
  conn <- local_features_connection("modern")

  pending <- conn$request_async(
    "tools/call",
    list(name = "slow", arguments = list(seconds = 0.5))
  )
  expect_length(conn$request("tools/list")$tools, 3)
  expect_equal(wait_for_promise(pending)$content[[1]]$text, "done")
})

test_that("$cancel() rejects requests that are waiting", {
  skip_on_cran()
  conn <- local_features_connection("modern")

  pending <- conn$request_async(
    "tools/call",
    list(name = "slow", arguments = list(seconds = 1))
  )
  expect_equal(conn$cancel(), 1)
  expect_equal(conn$cancel(), 0)
  expect_error(wait_for_promise(pending), class = "mcptools_cancelled")

  # the late reply to the cancelled request is dropped
  result <- wait_for_promise(conn$request_async("tools/call", list(name = "slow")))
  expect_equal(result$content[[1]]$text, "done")
})

test_that("non-blocking requests time out (stdio)", {
  skip_on_cran()
  conn <- local_features_connection("modern", timeout = 0.3)

  pending <- conn$request_async(
    "tools/call",
    list(name = "slow", arguments = list(seconds = 1))
  )
  expect_snapshot(wait_for_promise(pending), error = TRUE)
})

test_that("closing a connection rejects requests that are waiting", {
  skip_on_cran()
  conn <- local_features_connection("modern")

  pending <- conn$request_async(
    "tools/call",
    list(name = "slow", arguments = list(seconds = 1))
  )
  conn$close()
  expect_error(wait_for_promise(pending), class = "mcptools_cancelled")
  expect_snapshot(conn$request_async("tools/list"), error = TRUE)
})

test_that("`on_elicit` can answer with a promise in non-blocking requests", {
  skip_on_cran()

  for (version in c("modern", "legacy")) {
    conn <- local_features_connection(
      version,
      on_elicit = function(request) {
        promises::promise_resolve(list(action = "accept", content = list(name = "async")))
      }
    )
    tools <- conn$tools_list(async = TRUE)
    expect_equal(wait_for_promise(tool_named(tools, "ask")()), "hello async")

    # blocking requests can't wait for the promise
    expect_snapshot(
      tool_named(conn$tools_list(), "ask")(),
      error = TRUE,
      variant = version
    )
  }
})

test_that("non-blocking HTTP requests resolve and reject", {
  local_modern_http_mock(
    handlers = list("prompts/get" = function(req, message) {
      mock_json_response(
        req,
        jsonrpc_response(message$id, error = list(code = -32602, message = "No such prompt")),
        status = 400L
      )
    })
  )
  conn <- mcp_connection(modern_server)

  tools <- conn$tools_list(async = TRUE)
  expect_equal(wait_for_promise(tools[[1]]()), "ok")
  expect_error(
    wait_for_promise(conn$request_async("prompts/get", list(name = "x"))),
    class = "mcptools_jsonrpc_error"
  )
})

test_that("non-blocking requests work over real HTTP connections", {
  skip_on_cran()

  for (post_sse in c(FALSE, TRUE)) {
    server <- local_streamable_http_mock_server(post_sse = post_sse)
    conn <- mcp_connection(list(url = server$url))
    withr::defer(conn$close())

    echo <- conn$tools_list(async = TRUE)[[1]]
    expect_equal(wait_for_promise(echo(text = "hi")), "echo: hi")

    call <- server$requests()[[5]]
    expect_equal(call$body$method, "tools/call")
    expect_equal(call$headers$session_id, "session-1")
  }
})

test_that("$cancel() stops non-blocking HTTP requests", {
  seen <- local_modern_http_mock()
  conn <- mcp_connection(modern_server)

  pending <- conn$request_async("tools/call", list(name = "echo"))
  expect_equal(conn$cancel(), 1)
  expect_error(wait_for_promise(pending), class = "mcptools_cancelled")

  # closing the stream is the cancellation, so nothing else is sent
  later::run_now(0.1)
  expect_false("notifications/cancelled" %in% methods_sent(seen))
})
