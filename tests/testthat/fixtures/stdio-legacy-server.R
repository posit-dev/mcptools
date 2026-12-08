# A server that predates the 2026-07-28 release. It answers `server/discover`
# as older servers do, depending on `mode`: "method-not-found" (-32601),
# "invalid-params" (-32602), or "silent" (no reply).
mode <- commandArgs(TRUE)[[1]]

reply <- function(id, result = NULL, error = NULL) {
  message <- list(jsonrpc = "2.0", id = id, result = result, error = error)
  message <- message[!vapply(message, is.null, logical(1))]
  cat(jsonlite::toJSON(message, auto_unbox = TRUE), "\n", sep = "")
  flush(stdout())
}

empty_object <- structure(list(), names = character())

con <- file("stdin", "r")
while (length(line <- readLines(con, n = 1)) > 0) {
  msg <- jsonlite::parse_json(line)
  if (is.null(msg$id)) {
    next
  }

  if (identical(msg$method, "server/discover")) {
    if (identical(mode, "silent")) {
      next
    }
    code <- if (identical(mode, "invalid-params")) -32602L else -32601L
    reply(msg$id, error = list(code = code, message = "Unknown request"))
    next
  }

  result <- switch(
    msg$method,
    initialize = list(
      protocolVersion = "2025-11-25",
      capabilities = list(tools = empty_object),
      serverInfo = list(name = "legacy", version = "1.0.0")
    ),
    "tools/list" = list(
      tools = list(list(
        name = "echo",
        description = "Echo text.",
        inputSchema = list(
          type = "object",
          properties = list(text = list(type = "string")),
          required = list("text")
        )
      ))
    ),
    "tools/call" = {
      text <- paste("echo:", msg$params$arguments$text)
      if (!is.null(msg$params[["_meta"]])) {
        text <- paste(text, "(with _meta)")
      }
      list(content = list(list(type = "text", text = text)), isError = FALSE)
    }
  )
  reply(msg$id, result = result)
}
