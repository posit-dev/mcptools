# This file routes the messages a server sends besides the reply a blocking
# request is reading: notifications, the server's own requests, and replies to
# requests that wait in the background.

mcp_client_dispatch <- function(transport, message, call = caller_env()) {
  if (!is.list(message)) {
    return(invisible())
  }

  if (mcp_message_is_response(message)) {
    return(mcp_client_resolve_reply(transport, message))
  }

  if (!is_string(message$method)) {
    return(invisible())
  }

  if (!is.null(message$id)) {
    return(mcp_client_answer_server_request(transport, message, call = call))
  }

  mcp_client_handle_notification(transport, message)
}

mcp_transport_stdio_dispatch <- function(
  transport,
  lines,
  call = caller_env()
) {
  for (line in lines) {
    mcp_log_json_text("FROM SERVER: ", line)
    message <- tryCatch(jsonlite::parse_json(line), error = function(e) NULL)
    mcp_client_dispatch(transport, message, call = call)
  }
}

# replies ----------------------------------------------------------------------
# `on_reply` is called with the reply to request `id`, if one arrives before
# `mcp_unexpect_reply()`. Replies to other requests are stale and dropped.
mcp_expect_reply <- function(transport, id, on_reply) {
  transport$pending[[mcp_id_key(id)]] <- on_reply
  invisible(transport)
}

mcp_unexpect_reply <- function(transport, id) {
  transport$pending[[mcp_id_key(id)]] <- NULL
  invisible(transport)
}

mcp_client_resolve_reply <- function(transport, response) {
  key <- mcp_id_key(response$id)
  on_reply <- transport$pending[[key]]
  if (is.null(on_reply)) {
    return(invisible(FALSE))
  }

  transport$pending[[key]] <- NULL
  on_reply(response)
  invisible(TRUE)
}

mcp_id_key <- function(id) {
  format(id, scientific = FALSE)
}

# server requests --------------------------------------------------------------
mcp_client_answer_server_request <- function(
  transport,
  message,
  call = caller_env()
) {
  if (
    identical(message$method, "elicitation/create") &&
      !is.null(transport$callbacks$on_elicit)
  ) {
    return(mcp_answer_elicitation(transport, message, call = call))
  }

  response <- if (identical(message$method, "ping")) {
    jsonrpc_response(message$id, result = named_list())
  } else {
    jsonrpc_response(
      message$id,
      error = list(code = -32601, message = "Method not found")
    )
  }
  mcp_transport_notify(transport, response, call = call)
}

# The server waits for an answer, so it gets one even if `on_elicit()` fails.
mcp_answer_elicitation <- function(transport, message, call = caller_env()) {
  send_answer <- function(answer) {
    mcp_transport_notify(
      transport,
      jsonrpc_response(message$id, result = answer),
      call = call
    )
  }
  send_failure <- function(err) {
    mcp_transport_notify(
      transport,
      jsonrpc_response(
        message$id,
        error = list(code = -32603, message = "The client failed to answer.")
      ),
      call = call
    )
    cnd_signal(err)
  }

  answer <- tryCatch(
    mcp_elicit(transport, message$params, call = call),
    error = send_failure
  )
  if (!promises::is.promise(answer)) {
    return(send_answer(answer))
  }

  if (isTRUE(transport$blocking)) {
    send_failure(mcp_promise_answer_error(call = call))
  }
  promises::then(answer, send_answer, onRejected = function(err) {
    mcp_transport_notify(
      transport,
      jsonrpc_response(
        message$id,
        error = list(code = -32603, message = "The client failed to answer.")
      ),
      call = call
    )
  })
  invisible()
}

# user input -------------------------------------------------------------------
# Asks `on_elicit()` to answer an `elicitation/create` request and returns the
# answer to send to the server, or a promise of it.
mcp_elicit <- function(transport, params, call = caller_env()) {
  params <- mcp_drop_meta(params %||% named_list())
  params$mode <- params$mode %||% "form"

  answer <- transport$callbacks$on_elicit(params)
  if (promises::is.promise(answer)) {
    return(promises::then(answer, function(answer) {
      mcp_check_elicit_answer(answer, call = call)
    }))
  }
  mcp_check_elicit_answer(answer, call = call)
}

mcp_check_elicit_answer <- function(answer, call = caller_env()) {
  actions <- c("accept", "decline", "cancel")
  if (
    !is.list(answer) ||
      !is_string(answer$action) ||
      !answer$action %in% actions ||
      (!is.null(answer$content) && !is_named(answer$content))
  ) {
    cli::cli_abort(
      c(
        "{.arg on_elicit} must return a list with an {.field action}.",
        i = "{.field action} is one of {.or {.val {actions}}}, and an
             accepted form also has named {.field content}."
      ),
      call = call
    )
  }

  drop_nulls(list(action = answer$action, content = answer$content))
}

# A blocked R can't run the event loop that would resolve the promise.
mcp_promise_answer_error <- function(call = caller_env()) {
  catch_cnd(
    cli::cli_abort(
      c(
        "{.arg on_elicit} returned a promise during a blocking request.",
        i = "Use a non-blocking method, like {.code $request_async()}, to
             answer with a promise."
      ),
      call = call
    ),
    classes = "error"
  )
}

# Servers on the 2026-07-28 release ask for input by replying that it's
# required; the client then retries the request with the answers. With
# `async = TRUE`, returns a promise of the retry's params.
mcp_input_retry_params <- function(
  transport,
  params,
  result,
  async = FALSE,
  call = caller_env()
) {
  responses <- mcp_input_responses(transport, result$inputRequests, call = call)
  with_responses <- function(responses) {
    params <- params %||% named_list()
    params$inputResponses <- if (length(responses) > 0) responses
    params$requestState <- result$requestState
    params
  }

  if (async) {
    return(promises::then(
      promises::promise_all(
        .list = lapply(responses, promises::promise_resolve)
      ),
      with_responses
    ))
  }
  if (any(vapply(responses, promises::is.promise, logical(1)))) {
    cnd_signal(mcp_promise_answer_error(call = call))
  }
  with_responses(responses)
}

mcp_input_responses <- function(transport, requests, call = caller_env()) {
  if (length(requests) == 0) {
    return(NULL)
  }

  lapply(requests, function(request) {
    if (!identical(request$method, "elicitation/create")) {
      cli::cli_abort(
        "The MCP server asked for input mcptools can't provide:
         {.field {request$method}}.",
        call = call
      )
    }
    if (is.null(transport$callbacks$on_elicit)) {
      cli::cli_abort(
        c(
          "The MCP server asked for input before it can respond.",
          i = "Supply {.arg on_elicit} to {.fun mcp_connection} to answer."
        ),
        call = call
      )
    }
    mcp_elicit(transport, request$params, call = call)
  })
}

mcp_max_input_rounds <- 10L

mcp_abort_input_rounds <- function(call = caller_env()) {
  cli::cli_abort(
    "The MCP server asked for input more than {mcp_max_input_rounds} times.",
    call = call
  )
}

# notifications ----------------------------------------------------------------
mcp_update_methods <- c(
  "notifications/tools/list_changed",
  "notifications/prompts/list_changed",
  "notifications/resources/list_changed",
  "notifications/resources/updated"
)

mcp_client_handle_notification <- function(transport, message) {
  method <- message$method
  params <- message$params %||% named_list()

  # On stdio, every subscription shares one channel.
  subscription <- params[["_meta"]][[meta_subscription_id]]
  if (
    !is.null(subscription) &&
      !mcp_jsonrpc_id_equal(subscription, transport$listen$id)
  ) {
    return(invisible())
  }

  if (identical(method, "notifications/progress")) {
    return(mcp_client_report_progress(transport, params))
  }

  if (method %in% mcp_update_methods) {
    return(mcp_call_back(
      transport$callbacks$on_update,
      list(method = method, params = mcp_drop_meta(params))
    ))
  }

  if (
    identical(method, "notifications/subscriptions/acknowledged") &&
      !is.null(transport$listen)
  ) {
    transport$listen$acknowledged <- params$notifications
  }

  # Servers end a subscription this way, e.g. when shutting down.
  if (
    identical(method, "notifications/cancelled") &&
      mcp_jsonrpc_id_equal(params$requestId, transport$listen$id)
  ) {
    transport$listen <- NULL
  }

  invisible()
}

mcp_drop_meta <- function(params) {
  params[["_meta"]] <- NULL
  params
}

# Callbacks for updates run whenever messages are read, including from the
# background, so their errors become warnings rather than failing the read.
mcp_call_back <- function(callback, value) {
  if (is.null(callback)) {
    return(invisible())
  }

  tryCatch(
    callback(value),
    error = function(err) {
      cli::cli_warn("An MCP connection callback failed.", parent = err)
    }
  )
  invisible()
}

# progress ---------------------------------------------------------------------
# Progress notifications name the request by its token, which is its id.
mcp_track_progress <- function(transport, message) {
  token <- message$params[["_meta"]]$progressToken
  if (is.null(token)) {
    return(invisible())
  }

  transport$progress[[mcp_id_key(token)]] <- list(
    method = message$method,
    params = mcp_drop_meta(message$params)
  )
  invisible()
}

mcp_untrack_progress <- function(transport, message) {
  token <- message$params[["_meta"]]$progressToken
  if (!is.null(token)) {
    transport$progress[[mcp_id_key(token)]] <- NULL
  }
  invisible()
}

mcp_client_report_progress <- function(transport, params) {
  if (is.null(params$progressToken)) {
    return(invisible())
  }
  request <- transport$progress[[mcp_id_key(params$progressToken)]]
  if (is.null(request)) {
    return(invisible())
  }

  fields <- intersect(c("progress", "total", "message"), names(params))
  mcp_call_back(
    transport$callbacks$on_progress,
    c(params[fields], list(request = request))
  )
}

# listening for updates --------------------------------------------------------
# Servers on the 2026-07-28 release send updates on a `subscriptions/listen`
# stream. Older servers send them unprompted: on stdio, alongside replies, and
# over HTTP, on an optional stream opened with a GET request.
mcp_client_listen <- function(transport, call = caller_env()) {
  filter <- mcp_listen_filter(transport$server$capabilities)
  if (length(filter) == 0) {
    return(invisible(FALSE))
  }

  modern <- is_modern_protocol_version(transport$protocol_version)
  if (identical(transport$type, "stdio")) {
    transport$listen <- list(id = NULL)
    if (modern) {
      message <- mcp_message(
        transport,
        "subscriptions/listen",
        list(notifications = filter)
      )
      transport$listen$id <- message$id
      # The server replies only when it ends the subscription.
      mcp_expect_reply(transport, message$id, function(response) {
        transport$listen <- NULL
      })
      mcp_transport_stdio_send(transport, message, expect_response = FALSE)
    }
    mcp_transport_poll_start(transport)
    return(invisible(TRUE))
  }

  if (modern) {
    message <- mcp_message(
      transport,
      "subscriptions/listen",
      list(notifications = filter)
    )
    req <- mcp_transport_http_request(transport, message)
    transport$listen <- list(id = message$id)
  } else {
    req <- mcp_listen_get_request(transport)
    transport$listen <- list(id = NULL)
  }

  mcp_http_stream(
    transport,
    req,
    on_message = function(message) {
      if (mcp_message_is_response(message)) {
        transport$listen <- NULL
        return(invisible())
      }
      mcp_client_dispatch(transport, message)
    },
    on_end = function(error) transport$listen <- NULL
  )
  invisible(TRUE)
}

mcp_listen_filter <- function(capabilities) {
  fields <- c(
    tools = "toolsListChanged",
    prompts = "promptsListChanged",
    resources = "resourcesListChanged"
  )

  filter <- named_list()
  for (capability in names(fields)) {
    if (isTRUE(capabilities[[capability]]$listChanged)) {
      filter[[fields[[capability]]]] <- TRUE
    }
  }
  filter
}

mcp_listen_get_request <- function(transport) {
  req <- httr2::request(transport$url)
  req <- httr2::req_method(req, "GET")
  req <- httr2::req_headers(req, Accept = "text/event-stream")
  mcp_transport_http_headers(req, transport)
}
