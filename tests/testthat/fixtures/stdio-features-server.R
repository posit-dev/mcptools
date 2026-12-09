# A server that reports progress and changes. `version` is "modern" for the
# 2026-07-28 release or "legacy" for 2025-11-25. Its tools:
# * `slow`: reports progress twice when asked, then replies.
# * `change`: replies, then says its tools changed after `delay` seconds.
version <- commandArgs(TRUE)[[1]]
modern <- identical(version, "modern")
`%||%` <- function(x, y) if (is.null(x)) y else x

send <- function(message) {
  message <- message[!vapply(message, is.null, logical(1))]
  cat(
    jsonlite::toJSON(message, auto_unbox = TRUE, null = "null"),
    "\n",
    sep = ""
  )
  flush(stdout())
}
reply <- function(id, result = NULL, error = NULL) {
  send(list(jsonrpc = "2.0", id = id, result = result, error = error))
}
notify <- function(method, params) {
  send(list(jsonrpc = "2.0", method = method, params = params))
}
text_result <- function(text) {
  list(
    resultType = if (modern) "complete",
    content = list(list(type = "text", text = text))
  )
}

empty_object <- structure(list(), names = character())
capabilities <- list(tools = list(listChanged = TRUE))
tools <- list(
  list(name = "slow", inputSchema = list(type = "object")),
  list(
    name = "change",
    inputSchema = list(
      type = "object",
      properties = list(delay = list(type = "number"))
    )
  )
)
listen_id <- NULL

con <- file("stdin", "r")
while (length(line <- readLines(con, n = 1)) > 0) {
  msg <- jsonlite::parse_json(line)
  method <- msg$method %||% ""
  token <- msg$params[["_meta"]]$progressToken

  if (is.null(msg$id)) {
    if (
      identical(method, "notifications/cancelled") &&
        identical(msg$params$requestId, listen_id)
    ) {
      listen_id <- NULL
    }
    next
  }
  if (is.null(msg$method)) {
    next
  }

  if (identical(method, "server/discover")) {
    if (!modern) {
      reply(msg$id, error = list(code = -32601, message = "Method not found"))
      next
    }
    result <- list(
      resultType = "complete",
      supportedVersions = list("2026-07-28"),
      capabilities = capabilities
    )
    result[["_meta"]] <- list(
      "io.modelcontextprotocol/serverInfo" = list(
        name = "features",
        version = "1.0.0"
      )
    )
    reply(msg$id, result)
  } else if (identical(method, "initialize")) {
    reply(
      msg$id,
      list(
        protocolVersion = "2025-11-25",
        capabilities = capabilities,
        serverInfo = list(name = "features", version = "1.0.0")
      )
    )
  } else if (identical(method, "subscriptions/listen")) {
    listen_id <- msg$id
    notify(
      "notifications/subscriptions/acknowledged",
      list(
        `_meta` = list("io.modelcontextprotocol/subscriptionId" = listen_id),
        notifications = msg$params$notifications
      )
    )
  } else if (identical(method, "tools/list")) {
    reply(msg$id, list(tools = tools))
  } else if (identical(method, "tools/call")) {
    name <- msg$params$name
    if (identical(name, "slow")) {
      if (!is.null(token)) {
        notify(
          "notifications/progress",
          list(progressToken = token, progress = 1, total = 2)
        )
        notify(
          "notifications/progress",
          list(
            progressToken = token,
            progress = 2,
            total = 2,
            message = "almost"
          )
        )
      }
      reply(msg$id, text_result("done"))
    } else if (identical(name, "change")) {
      reply(msg$id, text_result("changing"))
      Sys.sleep(msg$params$arguments$delay %||% 0)
      params <- empty_object
      if (modern) {
        if (is.null(listen_id)) {
          next
        }
        params <- list(
          `_meta` = list("io.modelcontextprotocol/subscriptionId" = listen_id)
        )
      }
      notify("notifications/tools/list_changed", params)
    }
  } else {
    reply(msg$id, error = list(code = -32601, message = "Method not found"))
  }
}
