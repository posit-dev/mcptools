#' R as a client: Connect to one MCP server
#'
#' @description
#' `mcp_connection()` opens a connection to one MCP server, giving access to
#' its tools, resources, and prompts along with the server's description of
#' itself. To register the tools of every configured server with an ellmer
#' chat in one step, see [mcp_tools()].
#'
#' Each call opens a new, independent connection, even to the same server.
#' Close it with `$close()`; otherwise, it closes when R garbage collects it.
#'
#' @param server The name of a server in the `config` file, or a list
#' configuring a server inline in the same format as an entry of the config
#' file's `mcpServers`, e.g. `list(command = "npx", args = c(...))` or
#' `list(url = "https://...")`.
#' @inheritParams client
#' @param on_progress A function to call when the server reports progress on a
#' request, or `NULL` to not ask for progress reports. See the Callbacks
#' section.
#' @param on_update A function to call when the server's tools, prompts, or
#' resources change, or `NULL` to not listen for changes. See the Callbacks
#' section.
#' @param on_elicit A function to answer the server's requests for input from
#' the user, or `NULL` to tell the server that the client can't answer them.
#' See the Callbacks section.
#'
#' @section Server details:
#'
#' * `$name`: the server's name in the config file. For inline configs, the
#'   name the server reports for itself.
#' * `$info`: the server's name, version, and other details it reports.
#' * `$capabilities`: the features the server advertises, such as `tools`,
#'   `resources`, and `prompts`.
#' * `$instructions`: the server's instructions for using it, if any.
#'
#' @section Methods:
#'
#' Methods named after an MCP request send that request, with slashes replaced
#' by underscores. Each checks that the server advertises the matching
#' capability before sending the request.
#'
#' * `$tools_list()`: the server's tools as ellmer tools, ready for a chat's
#'   `$register_tools()`. Each tool's `annotations` hold the server's hints, as
#'   described in [mcp_tools()], and the server's name as
#'   `annotations$mcp_server`.
#' * `$resources_list()`: a list describing each of the server's resources.
#' * `$resources_templates_list()`: a list describing each of the server's
#'   resource templates, i.e. patterns of resource URIs such as
#'   `repos/{owner}/{repo}`.
#' * `$resources_read(uri)`: the contents of the resource at `uri`, as a list
#'   of ellmer content that can be passed to a chat's `$chat()`.
#' * `$prompts_list()`: a list describing each of the server's prompts.
#' * `$prompts_get(name, ...)`: the prompt `name` filled in with the named
#'   arguments in `...`, as a list of ellmer turns.
#' * `$request(method, params = NULL)`: sends any MCP request, named as in the
#'   MCP specification (e.g. `"completion/complete"`), and returns the server's
#'   result without converting it. A JSON-RPC error from the server is raised
#'   as an R error.
#' * `$close()`: closes the connection.
#'
#' The server's `ignore_tools` setting hides matching tools from
#' `$tools_list()` and blocks calls to them through those tools. It doesn't
#' apply to `$request()`, which can list and call any tool. Enforce
#' permissions on the server if a tool must not be callable.
#'
#' @section Non-blocking calls:
#'
#' The methods above block R until the server replies. These don't, so that,
#' for example, a Shiny app stays responsive while a tool runs:
#'
#' * `$request_async(method, params = NULL)`: like `$request()`, but returns a
#'   promise of the result.
#' * `$tools_list(async = TRUE)`: tools whose calls return promises, for use
#'   with a chat's `$chat_async()` and `$stream_async()`.
#' * `$cancel()`: cancels this connection's non-blocking requests that are
#'   still waiting for a reply, rejecting their promises with an error of
#'   class `mcptools_cancelled`, and tells the server to stop working on them.
#'   Returns the number of requests cancelled. To cancel a blocking request,
#'   interrupt R, e.g. with Escape or Ctrl+C.
#'
#' Non-blocking requests wait at most the server's configured `timeout`.
#' Non-blocking HTTP requests don't follow redirects or start a new OAuth
#' sign-in; make a blocking request first if the server needs one.
#'
#' @section Callbacks:
#'
#' Servers can tell the client about progress and changes as they happen.
#' Supply functions to handle them, each taking one argument:
#'
#' * `on_progress(progress)`: `progress` is a list with the `progress` made so
#'   far, the expected `total` and a `message` if the server sent them, and the
#'   `request` it reports on, a list with its `method` and `params`.
#' * `on_update(update)`: `update` is a list with the notification's `method`,
#'   one of `"notifications/tools/list_changed"`,
#'   `"notifications/prompts/list_changed"`, or
#'   `"notifications/resources/list_changed"`, and its `params`. For example,
#'   call `$tools_list()` again to get the new tools. mcptools listens only for
#'   the changes the server says it reports.
#'
#' Messages are read while a request waits for its reply and, when there's
#' something to listen for, in the background while R is idle, e.g. between
#' console commands or inside a Shiny app. Errors in these callbacks become
#' warnings.
#'
#' Servers may also ask for input from the user while handling a request, for
#' example to confirm an action or ask for a missing argument:
#'
#' * `on_elicit(request)`: `request` holds the server's `message` for the
#'   user and its `mode`. In `"form"` mode, `request$requestedSchema` is a JSON
#'   schema describing the fields to fill in. In `"url"` mode, `request$url` is
#'   a page the user should visit, e.g. to sign in; show it to the user and
#'   ask before opening it. Return a list with an `action`, one of `"accept"`,
#'   `"decline"` (the user said no), or `"cancel"` (the user dismissed the
#'   request), and, for an accepted form, the user's answers as named
#'   `content`.
#'
#' Supplying `on_elicit` tells the server that the client can answer both
#' modes. Its errors are raised as errors from the request that the server
#' was handling.
#'
#' @returns
#' An R6 object with the fields and methods described above.
#'
#' @examples
#' \dontrun{
#' conn <- mcp_connection("example")
#'
#' conn$info
#' conn$capabilities
#'
#' chat <- ellmer::chat_anthropic()
#' chat$register_tools(conn$tools_list())
#'
#' conn$resources_list()
#' chat$chat("Summarize this file.", !!!conn$resources_read("file:///foo.txt"))
#'
#' conn$prompts_list()
#' conn$prompts_get("review", code = "x <- 1")
#'
#' # the same prompt request, without converting the reply
#' conn$request(
#'   "prompts/get",
#'   list(name = "review", arguments = list(code = "x <- 1"))
#' )
#'
#' conn$close()
#'
#' # answer the server's questions in the console
#' conn <- mcp_connection(
#'   "example",
#'   on_elicit = function(request) {
#'     answer <- readline(paste0(request$message, " (leave empty to decline) "))
#'     if (!nzchar(answer)) {
#'       return(list(action = "decline"))
#'     }
#'     field <- names(request$requestedSchema$properties)[[1]]
#'     list(action = "accept", content = rlang::set_names(list(answer), field))
#'   }
#' )
#' }
#' @export
mcp_connection <- function(
  server = NULL,
  config = NULL,
  on_progress = NULL,
  on_update = NULL,
  on_elicit = NULL
) {
  callbacks <- mcp_callbacks(
    on_progress = on_progress,
    on_update = on_update,
    on_elicit = on_elicit
  )
  if (is.list(server)) {
    return(McpConnection$new(
      server,
      callbacks = callbacks,
      call = current_env()
    ))
  }

  config <- config %||% mcp_client_config()
  servers <- read_mcp_config(config)
  if (!is_string(server) || !server %in% names(servers)) {
    error_unknown_mcp_server(server, servers, config)
  }

  McpConnection$new(
    servers[[server]],
    name = server,
    callbacks = callbacks,
    call = current_env()
  )
}

mcp_callbacks <- function(..., call = caller_env()) {
  callbacks <- list(...)
  for (name in names(callbacks)) {
    if (!is.null(callbacks[[name]]) && !is.function(callbacks[[name]])) {
      cli::cli_abort(
        "{.arg {name}} must be a function or {.code NULL}.",
        call = call
      )
    }
  }
  drop_nulls(callbacks)
}

error_unknown_mcp_server <- function(
  server,
  servers,
  config,
  call = caller_env()
) {
  cli::cli_abort(
    c(
      if (is_string(server)) {
        "The configuration file has no server named {.val {server}}."
      } else {
        "{.arg server} must be a server name or a list configuring a server."
      },
      i = "Configuration file: {.file {config}}.",
      i = if (length(servers) > 0) {
        "Configured servers: {.val {names(servers)}}."
      } else {
        "The file configures no servers."
      }
    ),
    call = call
  )
}

McpConnection <- R6::R6Class(
  "McpConnection",
  cloneable = FALSE,
  public = list(
    name = NULL,

    # `registered` connections belong to `mcp_tools()`.
    initialize = function(
      config,
      name = NULL,
      registered = FALSE,
      callbacks = list(),
      call = caller_env()
    ) {
      private$ignore_tools <- mcp_ignore_tools(
        config$ignore_tools %||% character(),
        call = call
      )
      private$transport <- mcp_transport_open(
        config,
        callbacks = callbacks,
        call = call
      )
      self$name <- name %||% self$info$name
      if (!is.null(callbacks$on_update)) {
        mcp_client_listen(private$transport, call = call)
      }

      private$registered <- registered
      if (registered) {
        the$mcp_servers[[name]] <- list(
          connection = self,
          call_tool = private$call_tool
        )
      }
    },

    tools_list = function(async = FALSE) {
      if (!is_bool(async)) {
        cli::cli_abort("{.arg async} must be {.code TRUE} or {.code FALSE}.")
      }
      private$check_capability("tools", "tools/list")
      tools <- mcp_request_list_all(private$transport, "tools/list", "tools")
      tools <- mcp_filter_tools(tools, private$ignore_tools)
      tools <- mcp_filter_header_tools(private$transport, tools)
      mcp_tools_as_ellmer(
        tools,
        server = self$name,
        call_tool = if (async) {
          private$call_tool_async
        } else {
          private$tool_caller()
        }
      )
    },

    resources_list = function() {
      private$check_capability("resources", "resources/list")
      mcp_request_list_all(private$transport, "resources/list", "resources")
    },

    resources_templates_list = function() {
      private$check_capability("resources", "resources/templates/list")
      mcp_request_list_all(
        private$transport,
        "resources/templates/list",
        "resourceTemplates"
      )
    },

    resources_read = function(uri) {
      private$check_capability("resources", "resources/read")
      result <- self$request("resources/read", list(uri = uri))
      lapply(result$contents %||% list(), mcp_resource_contents_as_ellmer)
    },

    prompts_list = function() {
      private$check_capability("prompts", "prompts/list")
      mcp_request_list_all(private$transport, "prompts/list", "prompts")
    },

    prompts_get = function(name, ...) {
      private$check_capability("prompts", "prompts/get")
      params <- list(name = name)
      arguments <- list2(...)
      if (length(arguments) > 0) {
        if (!is_named(arguments)) {
          cli::cli_abort("Prompt arguments in {.arg ...} must be named.")
        }
        params$arguments <- arguments
      }

      result <- self$request("prompts/get", params)
      lapply(result$messages %||% list(), mcp_prompt_message_as_ellmer)
    },

    request = function(method, params = NULL) {
      params <- private$request_params(method, params)
      private$check_open()

      response <- mcp_request(private$transport, method, params)
      mcp_response_result(response, method)
    },

    request_async = function(method, params = NULL) {
      params <- private$request_params(method, params)
      private$check_open()

      call <- current_env()
      promises::then(
        mcp_request_async(private$transport, method, params, call = call),
        function(response) mcp_response_result(response, method, call = call)
      )
    },

    cancel = function() {
      error <- mcp_cancelled_error(
        "The MCP request was cancelled.",
        call = NULL
      )
      invisible(mcp_cancel_requests(private$transport, error))
    },

    close = function() {
      if (private$closed) {
        return(invisible(FALSE))
      }

      private$closed <- TRUE
      if (
        private$registered &&
          identical(the$mcp_servers[[self$name]]$connection, self)
      ) {
        the$mcp_servers[[self$name]] <- NULL
      }
      mcp_transport_close(private$transport)
      invisible(TRUE)
    }
  ),

  active = list(
    info = function(value) private$server_field("info", value),
    capabilities = function(value) private$server_field("capabilities", value),
    instructions = function(value) private$server_field("instructions", value)
  ),

  private = list(
    transport = NULL,
    ignore_tools = character(),
    registered = FALSE,
    closed = FALSE,

    finalize = function() {
      try(self$close(), silent = TRUE)
    },

    server_field = function(field, value) {
      if (!missing(value)) {
        cli::cli_abort("{.field {field}} is read-only.", call = NULL)
      }
      private$transport$server[[field]]
    },

    check_open = function(call = caller_env()) {
      if (!private$closed) {
        return(invisible(TRUE))
      }

      cli::cli_abort(
        c(
          "This MCP connection is closed.",
          i = "Open a new one with {.fun mcp_connection}."
        ),
        call = call
      )
    },

    # The server's advertised capabilities say which requests it supports.
    check_capability = function(capability, method, call = caller_env()) {
      private$check_open(call = call)
      if (capability %in% names(self$capabilities)) {
        return(invisible(TRUE))
      }

      cli::cli_abort(
        c(
          "The MCP server doesn't advertise the {.field {capability}} \\
           capability, so mcptools won't send {.field {method}}.",
          i = "To send it anyway, use {.code $request(\"{method}\")}."
        ),
        call = call
      )
    },

    request_params = function(method, params, call = caller_env()) {
      if (!is_string(method)) {
        cli::cli_abort("{.arg method} must be a single string.", call = call)
      }
      # an empty list would be sent as a JSON array
      if (length(params) == 0) {
        params <- NULL
      }
      params
    },

    call_tool = function(tool, arguments) {
      params <- private$tool_params(tool, arguments)
      response <- mcp_request(private$transport, "tools/call", params)
      mcp_tool_result_as_ellmer(response)
    },

    call_tool_async = function(tool, arguments) {
      params <- private$tool_params(tool, arguments)
      promises::then(
        mcp_request_async(private$transport, "tools/call", params),
        mcp_tool_result_as_ellmer
      )
    },

    tool_params = function(tool, arguments, call = caller_env()) {
      private$check_open(call = call)
      if (mcp_tool_ignored(tool, private$ignore_tools)) {
        cli::cli_abort(
          "MCP tool is ignored and cannot be called: {.val {tool}}.",
          call = call
        )
      }

      params <- list(name = tool)
      if (length(arguments) > 0) {
        params$arguments <- arguments
      }
      params
    },

    # Tools from `mcp_tools()` call through its latest connection to the
    # server, so tools from earlier calls keep working after it reconnects.
    tool_caller = function() {
      if (!private$registered) {
        return(private$call_tool)
      }

      name <- self$name
      own <- private$call_tool
      function(tool, arguments) {
        call_tool <- the$mcp_servers[[name]]$call_tool %||% own
        call_tool(tool, arguments)
      }
    }
  )
)

mcp_response_result <- function(response, method, call = caller_env()) {
  if (is.null(response)) {
    cli::cli_abort(
      "The MCP server didn't respond to {.field {method}}.",
      call = call
    )
  }

  if (!is.null(response$error)) {
    mcp_abort_jsonrpc_error(response$error, call = call)
  }

  response$result
}

mcp_resource_contents_as_ellmer <- function(contents) {
  if (!is.null(contents$text)) {
    return(ellmer::ContentText(text = contents$text))
  }

  mime_type <- contents$mimeType %||% ""
  if (!is.null(contents$blob) && startsWith(mime_type, "image/")) {
    return(ellmer::ContentImageInline(type = mime_type, data = contents$blob))
  }

  mcp_content_as_json_text(contents)
}

mcp_prompt_message_as_ellmer <- function(message) {
  ellmer::Turn(message$role, list(mcp_content_as_ellmer(message$content)))
}
