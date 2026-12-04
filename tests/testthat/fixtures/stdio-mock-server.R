# Replies to each request after `params$sleep` seconds, first writing any
# lines in `params$before`.
con <- file("stdin", "r")
while (length(line <- readLines(con, n = 1)) > 0) {
  msg <- jsonlite::parse_json(line)
  if (!is.null(msg$params$sleep)) {
    Sys.sleep(msg$params$sleep)
  }
  response <- list(jsonrpc = "2.0", id = msg$id, result = list(id = msg$id))
  lines <- c(
    unlist(msg$params$before),
    jsonlite::toJSON(response, auto_unbox = TRUE)
  )
  cat(lines, sep = "\n")
  flush(stdout())
}
