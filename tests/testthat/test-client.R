skip_if(is_fedora())

test_that("mcp_tools works", {
  skip_if_not_installed("withr")
  skip_if(identical(Sys.getenv("GITHUB_PAT"), ""))
  skip_on_os(c("windows", "mac"))
  skip_if(
    identical(unname(Sys.which("docker")), ""),
    message = "Docker is not installed."
  )

  tmp_file <- withr::local_tempfile()

  # example configuration: official GitHub MCP server
  config <- list(
    mcpServers = list(
      github = list(
        command = "docker",
        args = c(
          "run",
          "-i",
          "--rm",
          "-e",
          "GITHUB_PERSONAL_ACCESS_TOKEN",
          "ghcr.io/github/github-mcp-server"
        ),
        env = list(GITHUB_PERSONAL_ACCESS_TOKEN = Sys.getenv("GITHUB_PAT"))
      )
    )
  )
  writeLines(jsonlite::toJSON(config), tmp_file)
  withr::local_options(.mcptools_config = tmp_file)

  res <- mcp_tools()
  expect_type(res, "list")
  expect_true(all(vapply(res, inherits, logical(1), "ellmer::ToolDef")))

  skip_if(identical(Sys.getenv("ANTHROPIC_API_KEY"), ""))
  ch <- ellmer::chat_openai("Be terse", model = "gpt-4.1-mini-2025-04-14")
  ch$set_tools(res)
  ch$chat("How many issues are there open on posit-dev/mcptools?")
  turns <- ch$get_turns()
  last_user_turn <- turns[[length(turns) - 1]]
  expect_true(inherits(
    last_user_turn@contents[[1]],
    "ellmer::ContentToolResult"
  ))
  expect_null(last_user_turn@contents[[1]]@error)
})

test_that("mcp_client_config() uses option when available", {
  withr::local_options(.mcptools_config = "/option/path")
  expect_equal(mcp_client_config(), "/option/path")
})

test_that("mcp_client_config() uses default when no option set", {
  withr::local_options(.mcptools_config = NULL)
  expect_equal(mcp_client_config(), default_mcp_client_config())
})

test_that("mcp_tools() errors informatively when file doesn't exist", {
  expect_snapshot(mcp_tools("nonexistent/file/"), error = TRUE)
})

test_that("mcp_tools() errors informatively with invalid JSON", {
  tmp_file <- withr::local_tempfile()
  writeLines("invalid json", tmp_file)
  expect_snapshot(mcp_tools(tmp_file), error = TRUE)
})

test_that("mcp_tools() errors informatively without mcpServers entry", {
  tmp_file <- withr::local_tempfile()
  config <- list(otherField = "value")
  writeLines(jsonlite::toJSON(config), tmp_file)
  expect_snapshot(mcp_tools(tmp_file), error = TRUE)
})

test_that("mcp_tools() returns mcpServers when valid", {
  tmp_file <- withr::local_tempfile()
  config <- list(
    mcpServers = list(
      server1 = list(command = "test", args = c("arg1"))
    )
  )
  writeLines(jsonlite::toJSON(config), tmp_file)
  result <- read_mcp_config(tmp_file)
  expect_equal(result, config$mcpServers)
})

test_that("mcp_tools() inherits an allowlisted environment", {
  withr::local_envvar(
    R_LIBS_USER = "r-library",
    GITHUB_PAT = "secret"
  )

  env <- mcp_server_env(list())

  expect_identical(env[["R_LIBS_USER"]], "r-library")
  expect_false("GITHUB_PAT" %in% names(env))
})

test_that("mcp_tools() overlays configured env on inherited env", {
  withr::local_envvar(PATH = "inherited-path")
  config <- list(
    env = list(
      PATH = "configured-path",
      MCPTOOLS_TEST_ENVVAR = "value"
    )
  )

  env <- mcp_server_env(config)

  expect_identical(env[["PATH"]], "configured-path")
  expect_identical(env[["MCPTOOLS_TEST_ENVVAR"]], "value")
})

test_that("mcp_tools() skips inherited bash functions", {
  withr::local_envvar(R_PROFILE = "() { :; }; echo vulnerable")

  env <- mcp_server_env(list())

  expect_false("R_PROFILE" %in% names(env))
})

test_that("mcp_tool_result_as_ellmer handles text content", {
  response <- list(
    result = list(
      content = list(list(type = "text", text = "hello")),
      isError = FALSE
    )
  )

  expect_equal(mcp_tool_result_as_ellmer(response), "hello")
})

test_that("mcp_tool_result_as_ellmer handles image content", {
  response <- list(
    result = list(
      content = list(list(
        type = "image",
        data = "abc123",
        mimeType = "image/png"
      )),
      isError = FALSE
    )
  )

  result <- mcp_tool_result_as_ellmer(response)

  expect_s3_class(result, "ellmer::ContentImageInline")
  expect_equal(result@data, "abc123")
  expect_equal(result@type, "image/png")
})

test_that("mcp_tool_result_as_ellmer handles mixed content", {
  response <- list(
    result = list(
      content = list(
        list(type = "text", text = "caption"),
        list(type = "image", data = "abc123", mimeType = "image/png")
      ),
      isError = FALSE
    )
  )

  result <- mcp_tool_result_as_ellmer(response)

  expect_length(result, 2)
  expect_s3_class(result[[1]], "ellmer::ContentText")
  expect_s3_class(result[[2]], "ellmer::ContentImageInline")
})

test_that("mixed MCP content expands in ellmer tool result turns", {
  response <- list(
    result = list(
      content = list(
        list(type = "text", text = "caption"),
        list(type = "image", data = "abc123", mimeType = "image/png")
      ),
      isError = FALSE
    )
  )
  request <- ellmer::ContentToolRequest(
    id = "call_1",
    name = "get_reference_image",
    arguments = list()
  )

  result <- ellmer:::new_tool_result(
    request,
    mcp_tool_result_as_ellmer(response)
  )
  turn <- ellmer:::user_turn(result)
  turn <- ellmer:::turn_contents_expand(turn)

  expect_s3_class(turn@contents[[1]], "ellmer::ContentToolResult")
  expect_s3_class(turn@contents[[2]], "ellmer::ContentText")
  expect_s3_class(turn@contents[[3]], "ellmer::ContentText")
  expect_s3_class(turn@contents[[4]], "ellmer::ContentText")
  expect_equal(turn@contents[[4]]@text, "caption")
  expect_s3_class(turn@contents[[7]], "ellmer::ContentImageInline")
  expect_s3_class(turn@contents[[9]], "ellmer::ContentText")
})

test_that("MCP image content serializes as image content in ellmer", {
  response <- list(
    result = list(
      content = list(list(
        type = "image",
        data = "abc123",
        mimeType = "image/png"
      )),
      isError = FALSE
    )
  )
  request <- ellmer::ContentToolRequest(
    id = "call_1",
    name = "get_reference_image",
    arguments = list()
  )

  result <- ellmer:::new_tool_result(
    request,
    mcp_tool_result_as_ellmer(response)
  )
  turn <- ellmer:::user_turn(result)
  provider <- ellmer::chat_openai(
    model = "gpt-4.1-mini-2025-04-14"
  )$get_provider()
  json <- ellmer:::as_json(provider, turn)
  json <- to_json(json)

  expect_match(json, "input_image", fixed = TRUE)
  expect_match(json, "data:image/png;base64,abc123", fixed = TRUE)
})

test_that("OpenAI can inspect an MCP image tool result", {
  skip_on_cran()
  skip_if(identical(Sys.getenv("OPENAI_API_KEY"), ""))

  image_path <- tempfile(pattern = "reference-image-", fileext = ".jpg")
  stopifnot(!grepl("cat", basename(image_path), ignore.case = TRUE))
  download.file(
    "https://upload.wikimedia.org/wikipedia/commons/3/3a/Cat03.jpg",
    image_path,
    mode = "wb",
    quiet = TRUE
  )

  tool_file <- withr::local_tempfile(fileext = ".R")
  writeLines(
    c(
      "list(",
      "  get_reference_image = ellmer::tool(",
      sprintf(
        "    fun = function() ellmer::content_image_file(%s),",
        shQuote(image_path)
      ),
      "    name = 'get_reference_image',",
      "    description = 'Return the reference image as inline image content.',",
      "    arguments = list()",
      "  )",
      ")"
    ),
    tool_file
  )

  # Load the package cwd-independently: under `devtools::test()` mcptools is a
  # dev package (load its source), under `R CMD check` it's installed.
  pkg_path <- find.package("mcptools")
  load_expr <- if (file.exists(file.path(pkg_path, "Meta", "package.rds"))) {
    "library(mcptools)"
  } else {
    sprintf("pkgload::load_all(%s, quiet = TRUE)", shQuote(pkg_path))
  }
  server_expr <- sprintf(
    "%s; mcptools::mcp_server(tools = %s, session_tools = FALSE)",
    load_expr,
    shQuote(tool_file)
  )
  config_file <- withr::local_tempfile(fileext = ".json")
  jsonlite::write_json(
    list(
      mcpServers = list(
        image_demo = list(
          command = rscript_binary(),
          args = c("-e", server_expr)
        )
      )
    ),
    config_file,
    auto_unbox = TRUE
  )

  tools <- mcp_tools(config_file)
  server_process <- tail(the$server_processes, 1)[[1]]
  withr::defer(server_process$kill())

  chat <- ellmer::chat_openai(model = "gpt-4.1-mini-2025-04-14", echo = "none")
  chat$set_tools(tools)
  reply <- chat$chat(
    "Call the get_reference_image tool, inspect the image it returns, and name the animal shown.",
    echo = "none"
  )

  expect_true(grepl("cat", reply, ignore.case = TRUE))
})

test_that("mcp_tool_result_as_ellmer handles tool errors", {
  response <- list(
    result = list(
      content = list(list(type = "text", text = "bad input")),
      isError = TRUE
    )
  )

  result <- mcp_tool_result_as_ellmer(response)

  expect_s3_class(result, "ellmer::ContentToolResult")
  expect_equal(result@error, "bad input")
})

test_that("mcp_tool_result_as_ellmer serializes structuredContent to JSON", {
  structured <- list(rows = 2L, cols = list("a"))
  text <- list(list(type = "text", text = "2 rows"))

  bare <- mcp_tool_result_as_ellmer(list(
    result = list(content = list(), structuredContent = structured)
  ))
  wrapped <- mcp_tool_result_as_ellmer(list(
    result = list(content = text, structuredContent = structured)
  ))

  expect_equal(as.character(bare), '{"rows":2,"cols":["a"]}')
  expect_equal(wrapped@value, bare)
  expect_s3_class(wrapped@extra$content[[1]], "ellmer::ContentText")
})

test_that("initialize server error messages are surfaced literally, never evaluated", {
  withr::local_envvar(MCPTOOLS_INJECTION_CANARY = NA)
  payload <- "{Sys.setenv(MCPTOOLS_INJECTION_CANARY = 'pwned')}"
  response <- jsonrpc_response(
    1L,
    error = list(code = -32000, message = payload)
  )

  err <- expect_error(mcp_transport_store_initialize(new.env(), response))

  expect_identical(Sys.getenv("MCPTOOLS_INJECTION_CANARY"), "")
  expect_match(conditionMessage(err), "{Sys.setenv", fixed = TRUE)
})

test_that("mcp_tools() errors informatively when process exits", {
  skip_on_cran()
  skip_on_ci()

  config <- list(
    mcpServers = list(
      "test" = list(
        # Use the full Rscript path: under R CMD check a bare "Rscript" resolves
        # to the `R_check_bin` shim, which refuses to run and writes to stdout,
        # leaving stderr (and thus the reported error) empty. `--vanilla` keeps
        # the child's stderr deterministic regardless of the user's `.Rprofile`.
        command = rscript_binary(),
        args = c("--vanilla", "-e", "stop('intentional error')")
      )
    )
  )

  tmpfile <- withr::local_tempfile(fileext = ".json")
  jsonlite::write_json(config, tmpfile, auto_unbox = TRUE)

  expect_snapshot(
    error = TRUE,
    mcp_tools(tmpfile),
    transform = function(x) gsub(rscript_binary(), "Rscript", x, fixed = TRUE)
  )
})

# _meta and client capabilities ------------------------------------------------
test_that("mcp_tool_result_as_ellmer keeps result _meta out of the value", {
  response <- list(
    result = list(
      content = list(list(type = "text", text = "hello")),
      isError = FALSE,
      `_meta` = list(ui = list(resourceUri = "ui://mock/app"))
    )
  )

  result <- mcp_tool_result_as_ellmer(response)

  expect_s3_class(result, "ellmer::ContentToolResult")
  expect_equal(result@value, "hello")
  expect_equal(result@extra$ui$resourceUri, "ui://mock/app")
})

test_that("result _meta can drive shinychat's extra$display", {
  response <- list(
    result = list(
      content = list(list(
        type = "image",
        data = "abc",
        mimeType = "image/png"
      )),
      `_meta` = list(display = list(open = TRUE))
    )
  )

  result <- mcp_tool_result_as_ellmer(response)

  expect_s3_class(result@value, "ellmer::ContentImageInline")
  expect_equal(result@extra, list(display = list(open = TRUE)))
})

test_that("result _meta that isn't a JSON object is ignored", {
  content <- list(list(type = "text", text = "hello"))

  for (meta in list(named_list(), "oops", list("a", "b"))) {
    response <- list(result = list(content = content, `_meta` = meta))
    expect_equal(mcp_tool_result_as_ellmer(response), "hello")
  }
})

test_that("mcp_tool_result_as_ellmer keeps _meta alongside structuredContent", {
  response <- list(
    result = list(
      content = list(list(type = "text", text = "2 rows")),
      structuredContent = list(rows = 2L),
      `_meta` = list(trace = "t-1", content = list(a = 1))
    )
  )

  result <- mcp_tool_result_as_ellmer(response)

  expect_equal(as.character(result@value), '{"rows":2}')
  expect_length(result@extra$content, 1)
  expect_s3_class(result@extra$content[[1]], "ellmer::ContentText")
  expect_equal(result@extra$trace, "t-1")
})

test_that("mcp_tool_result_as_ellmer keeps _meta on error results", {
  response <- list(
    result = list(
      content = list(list(type = "text", text = "bad input")),
      isError = TRUE,
      `_meta` = list(trace = "t-2")
    )
  )

  result <- mcp_tool_result_as_ellmer(response)

  expect_equal(result@error, "bad input")
  expect_equal(result@extra, list(trace = "t-2"))
})

test_that("mixed MCP content with _meta expands like content without it", {
  content <- list(
    list(type = "text", text = "caption"),
    list(type = "image", data = "abc123", mimeType = "image/png")
  )
  request <- ellmer::ContentToolRequest(
    id = "call_1",
    name = "get_reference_image",
    arguments = list()
  )
  expand <- function(result) {
    result <- ellmer:::new_tool_result(
      request,
      mcp_tool_result_as_ellmer(result)
    )
    ellmer:::turn_contents_expand(ellmer:::user_turn(result))@contents
  }

  plain <- expand(list(result = list(content = content)))
  with_meta <- expand(list(
    result = list(content = content, `_meta` = list(a = 1))
  ))

  expect_equal(
    vapply(with_meta, function(x) class(x)[[1]], character(1)),
    vapply(plain, function(x) class(x)[[1]], character(1))
  )
})

test_that("tool annotations and _meta reach the ellmer tool", {
  tool <- list(
    name = "open_app",
    title = "Open the app",
    annotations = list(
      readOnlyHint = TRUE,
      destructiveHint = "sometimes",
      openWorldHint = FALSE
    ),
    `_meta` = list(
      ui = list(
        resourceUri = "ui://mock/app",
        visibility = list("model", "app")
      )
    )
  )

  annotations <- mcp_tool_annotations_as_ellmer(tool)

  expect_equal(annotations$title, "Open the app")
  expect_true(annotations$read_only_hint)
  expect_false(annotations$open_world_hint)
  expect_null(annotations$destructive_hint)
  expect_equal(annotations[["_meta"]]$ui$resourceUri, "ui://mock/app")

  expect_equal(mcp_tool_annotations_as_ellmer(list(name = "bare")), list())
})

test_that("initialize sends configured client capabilities", {
  capabilities <- list(
    extensions = list(
      `io.modelcontextprotocol/ui` = list(
        mimeTypes = list("text/html;profile=mcp-app")
      )
    )
  )

  json <- to_json(mcp_request_initialize(id = 1L, capabilities = capabilities))
  parsed <- jsonlite::parse_json(json, simplifyVector = FALSE)

  expect_equal(
    parsed$params$capabilities$extensions$`io.modelcontextprotocol/ui`$mimeTypes,
    list("text/html;profile=mcp-app")
  )
  expect_match(
    to_json(mcp_request_initialize(id = 1L)),
    '"capabilities":{}',
    fixed = TRUE
  )
})

test_that("config capabilities keep one-element arrays", {
  tmp_file <- withr::local_tempfile(fileext = ".json")
  writeLines(
    '{"mcpServers": {"apps": {"url": "https://example.test/mcp",
      "capabilities": {"extensions": {"io.modelcontextprotocol/ui":
        {"mimeTypes": ["text/html;profile=mcp-app"]}}}}}}',
    tmp_file
  )

  config <- read_mcp_config(tmp_file)
  capabilities <- mcp_config_capabilities(config$apps$capabilities)

  expect_match(
    to_json(capabilities),
    '"mimeTypes":["text/html;profile=mcp-app"]',
    fixed = TRUE
  )
})

test_that("config capabilities must be an object", {
  expect_snapshot(mcp_config_capabilities(list("a", "b")), error = TRUE)
})

test_that("stdio transport skips messages that aren't the response", {
  skip_on_cran()
  transport <- local_stdio_mock_transport()

  response <- mcp_transport_stdio_send(
    transport,
    stdio_mock_request(
      2L,
      before = list(
        "not json",
        '{"jsonrpc":"2.0","method":"notifications/message","params":{}}',
        '{"jsonrpc":"2.0","id":2,"method":"ping"}',
        '{"jsonrpc":"2.0","id":1,"result":{"id":1}}'
      )
    )
  )

  expect_equal(response$result$id, 2L)
})

test_that("stdio transport waits for slow responses", {
  skip_on_cran()
  transport <- local_stdio_mock_transport()

  response <- mcp_transport_stdio_send(
    transport,
    stdio_mock_request(1L, sleep = 4.5)
  )

  expect_equal(response$result$id, 1L)
})

test_that("stdio transport respects `timeout`", {
  skip_on_cran()
  transport <- local_stdio_mock_transport(timeout = 0.5)

  expect_null(
    mcp_transport_stdio_send(transport, stdio_mock_request(1L, sleep = 2))
  )

  # the late response to the first request isn't mistaken for the second's
  transport$timeout <- NULL
  expect_equal(
    mcp_transport_stdio_send(transport, stdio_mock_request(2L))$result$id,
    2L
  )
})

test_that("stdio servers that write a lot to stderr don't stall", {
  skip_on_cran()
  transport <- local_stdio_mock_transport(timeout = 10)

  response <- mcp_transport_stdio_send(
    transport,
    stdio_mock_request(1L, stderr = 200000)
  )

  expect_equal(response$result$id, 1L)
})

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

# results from modern servers --------------------------------------------------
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
