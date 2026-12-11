# A server that reports progress and changes. `version` is "modern" for the
# 2026-07-28 release or "legacy" for 2025-11-25. Its tools:
# * `slow`: waits `seconds`, reports progress twice when asked, then replies.
# * `change`: replies, then says its tools changed after `delay` seconds.
# * `ask`: asks the user for a name, then greets them.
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
  list(
    name = "slow",
    inputSchema = list(
      type = "object",
      properties = list(seconds = list(type = "number"))
    )
  ),
  list(name = "ask", inputSchema = list(type = "object")),
  list(
    name = "change",
    inputSchema = list(
      type = "object",
      properties = list(delay = list(type = "number"))
    )
  )
)
listen_id <- NULL
client_capabilities <- NULL
name_schema <- list(
  type = "object",
  properties = list(name = list(type = "string")),
  required = list("name")
)

con <- file("stdin", "r")
while (length(line <- readLines(con, n = 1)) > 0) {
  msg <- jsonlite::parse_json(line)
  method <- msg$method %||% ""
  token <- msg$params[["_meta"]]$progressToken
  if (modern) {
    client_capabilities <- msg$params[["_meta"]][[
      "io.modelcontextprotocol/clientCapabilities"
    ]]
  }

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
    client_capabilities <- msg$params$capabilities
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
      Sys.sleep(msg$params$arguments$seconds %||% 0)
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
    } else if (identical(name, "ask")) {
      if (is.null(client_capabilities$elicitation)) {
        reply(
          msg$id,
          error = list(code = -32602, message = "Can't ask for input")
        )
        next
      }
      question <- list(message = "Your name?", requestedSchema = name_schema)

      if (modern) {
        answer <- msg$params$inputResponses$name
        if (is.null(answer)) {
          reply(
            msg$id,
            list(
              resultType = "input_required",
              inputRequests = list(
                name = list(
                  method = "elicitation/create",
                  params = c(list(mode = "form"), question)
                )
              ),
              requestState = "state-1"
            )
          )
          next
        }
        if (!identical(msg$params$requestState, "state-1")) {
          reply(
            msg$id,
            error = list(code = -32602, message = "Bad requestState")
          )
          next
        }
      } else {
        send(list(
          jsonrpc = "2.0",
          id = "elicit-1",
          method = "elicitation/create",
          params = question
        ))
        repeat {
          answer <- jsonlite::parse_json(readLines(con, n = 1))
          if (identical(answer$id, "elicit-1")) break
        }
        answer <- answer$result
      }

      text <- if (identical(answer$action, "accept")) {
        paste("hello", answer$content$name)
      } else {
        answer$action %||% "error"
      }
      reply(msg$id, text_result(text))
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
