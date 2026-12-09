# This file reads from servers without blocking R. A transport with something
# to wait for, like a stream of updates, schedules itself on the later event
# loop, which runs while the console is idle and inside Shiny apps.

# background polling -----------------------------------------------------------
mcp_transport_poll_start <- function(transport) {
  if (isTRUE(transport$polling) || isTRUE(transport$closed)) {
    return(invisible(FALSE))
  }

  transport$polling <- TRUE
  later::later(function() mcp_transport_poll(transport), 0)
  invisible(TRUE)
}

# The poll references the transport rather than the connection, so that the
# connection can still be garbage collected, closing the transport.
mcp_transport_poll <- function(transport) {
  if (isTRUE(transport$closed)) {
    transport$polling <- FALSE
    return(invisible())
  }

  tryCatch(
    mcp_transport_poll_once(transport),
    error = function(err) {
      cli::cli_warn("Reading from the MCP server failed.", parent = err)
    }
  )

  if (!mcp_transport_waiting(transport)) {
    transport$polling <- FALSE
    return(invisible())
  }

  later::later(function() mcp_transport_poll(transport), mcp_poll_interval)
}

mcp_poll_interval <- 0.05

mcp_transport_poll_once <- function(transport) {
  if (identical(transport$type, "stdio")) {
    process <- transport$process
    mcp_transport_stdio_dispatch(transport, process$read_output_lines())
    if (!process$is_alive() && !process$is_incomplete_output()) {
      mcp_transport_lost(transport, "The MCP server process exited.")
    }
  }

  if (!is.null(transport$pool)) {
    curl::multi_run(timeout = 0, poll = FALSE, pool = transport$pool)
  }

  invisible()
}

mcp_transport_waiting <- function(transport) {
  if (isTRUE(transport$closed)) {
    return(FALSE)
  }

  length(transport$pending) > 0 ||
    !is.null(transport$listen) ||
    (!is.null(transport$pool) && length(curl::multi_list(transport$pool)) > 0)
}

# Replies that are still expected will never arrive.
mcp_transport_lost <- function(transport, message) {
  transport$listen <- NULL
  pending <- transport$pending
  transport$pending <- list()
  for (on_reply in pending) {
    on_reply(list(error = list(code = NA, message = message), lost = TRUE))
  }
  invisible()
}

# HTTP streams -----------------------------------------------------------------
# Sends `req` without waiting for the reply. Each JSON-RPC message in the
# reply, whether one JSON body or a stream of server-sent events, goes to
# `on_message`; once the reply ends, `on_end` is called with `NULL` or, if the
# request failed, an error. Returns a function that cancels the request.
mcp_http_stream <- function(
  transport,
  req,
  on_message,
  on_end,
  timeout = NULL
) {
  stream <- new_environment(list(
    on_message = on_message,
    on_end = on_end,
    status = NULL,
    sse = FALSE,
    buffer = raw(),
    ended = FALSE
  ))

  body <- httr2::req_get_body(req, obfuscated = "reveal")
  if (!is.null(body)) {
    mcp_log_json_message("FROM CLIENT: ", body)
  }

  # Honor httr2's mocking, as `httr2::req_perform()` does, so tests can mock
  # these requests like the others.
  mock <- getOption("httr2_mock")
  if (!is.null(mock)) {
    later::later(function() mcp_http_stream_mocked(stream, req, mock), 0)
    return(function() mcp_http_stream_end(stream, NULL))
  }

  handle <- mcp_curl_handle(req, timeout = timeout)
  curl::multi_add(
    handle,
    data = function(chunk, ...) {
      if (is.null(stream$status)) {
        info <- curl::handle_data(handle)
        mcp_http_stream_start(stream, info$status_code, info$type)
      }
      mcp_http_stream_data(stream, chunk)
    },
    done = function(res) {
      if (is.null(stream$status)) {
        mcp_http_stream_start(stream, res$status_code, res$type)
      }
      mcp_http_stream_done(stream)
    },
    fail = function(message) {
      mcp_http_stream_end(stream, simpleError(message))
    },
    pool = mcp_transport_pool(transport)
  )
  mcp_transport_poll_start(transport)

  function() {
    curl::multi_cancel(handle)
    mcp_http_stream_end(stream, NULL)
  }
}

mcp_transport_pool <- function(transport) {
  transport$pool <- transport$pool %||% curl::new_pool()
  transport$pool
}

mcp_transport_cancel_streams <- function(transport) {
  if (is.null(transport$pool)) {
    return(invisible())
  }

  for (handle in curl::multi_list(transport$pool)) {
    curl::multi_cancel(handle)
  }
  invisible()
}

mcp_curl_handle <- function(req, timeout = NULL) {
  handle <- curl::new_handle(
    url = httr2::req_get_url(req),
    followlocation = FALSE
  )
  headers <- httr2::req_get_headers(req, redacted = "reveal")

  body <- httr2::req_get_body(req, obfuscated = "reveal")
  if (!is.null(body)) {
    json <- jsonlite::toJSON(
      body,
      auto_unbox = TRUE,
      null = "null",
      digits = 22
    )
    curl::handle_setopt(handle, postfields = as.character(json))
    headers[["Content-Type"]] <- "application/json"
  }

  if (!is.null(timeout)) {
    curl::handle_setopt(handle, timeout_ms = timeout * 1000)
  }

  do.call(curl::handle_setheaders, c(list(handle), headers))
  handle
}

mcp_http_stream_mocked <- function(stream, req, mock) {
  resp <- rlang::as_function(mock)(req)
  if (is.null(resp)) {
    return(mcp_http_stream_end(stream, simpleError("No mocked response.")))
  }

  mcp_http_stream_start(
    stream,
    httr2::resp_status(resp),
    httr2::resp_content_type(resp)
  )
  body <- if (httr2::resp_has_body(resp)) httr2::resp_body_raw(resp) else raw()
  mcp_http_stream_data(stream, body)
  mcp_http_stream_done(stream)
}

mcp_http_stream_start <- function(stream, status, content_type) {
  stream$status <- status
  stream$sse <- status < 300 &&
    grepl("text/event-stream", content_type %||% "", fixed = TRUE)
}

mcp_http_stream_data <- function(stream, chunk) {
  if (stream$ended) {
    return(invisible())
  }

  # Carriage returns only ever separate lines in SSE, and JSON escapes them.
  stream$buffer <- c(stream$buffer, chunk[chunk != as.raw(13L)])
  if (!stream$sse) {
    return(invisible())
  }

  # Events end with a blank line; anything after the last one is incomplete.
  newline <- which(stream$buffer == as.raw(10L))
  ends <- newline[diff(c(-1L, newline)) == 1L]
  if (length(ends) == 0) {
    return(invisible())
  }

  last <- ends[[length(ends)]]
  complete <- stream$buffer[seq_len(last)]
  stream$buffer <- stream$buffer[-seq_len(last)]
  for (event in mcp_parse_sse_events(rawToChar(complete))) {
    mcp_http_stream_message(stream, event$data)
  }
}

mcp_http_stream_done <- function(stream) {
  if (stream$ended) {
    return(invisible())
  }

  if (stream$sse) {
    stream$buffer <- c(stream$buffer, charToRaw("\n\n"))
    mcp_http_stream_data(stream, raw())
    return(mcp_http_stream_end(stream, NULL))
  }

  text <- rawToChar(stream$buffer)
  # Servers on the 2026-07-28 release send some errors with a 4xx status.
  if (stream$status < 300 || stream$status < 500 && nzchar(text)) {
    if (mcp_http_stream_message(stream, text)) {
      return(mcp_http_stream_end(stream, NULL))
    }
  }

  if (stream$status >= 300) {
    return(mcp_http_stream_end(
      stream,
      simpleError(sprintf(
        "MCP HTTP request failed with status %d.",
        stream$status
      ))
    ))
  }
  mcp_http_stream_end(stream, NULL)
}

# Returns whether `text` held a JSON-RPC message.
mcp_http_stream_message <- function(stream, text) {
  if (!nzchar(text)) {
    return(FALSE)
  }

  mcp_log_json_text("FROM SERVER: ", text)
  message <- tryCatch(jsonlite::parse_json(text), error = function(e) NULL)
  if (!is.list(message) || !identical(message$jsonrpc, "2.0")) {
    return(FALSE)
  }

  stream$on_message(message)
  TRUE
}

mcp_http_stream_end <- function(stream, error) {
  if (stream$ended) {
    return(invisible())
  }

  stream$ended <- TRUE
  stream$on_end(error)
}
