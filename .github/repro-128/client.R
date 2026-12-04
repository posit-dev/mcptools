variant <- commandArgs(trailingOnly = TRUE)[1]
cat("==== variant:", variant, "on", R.version$platform, "\n")
p <- processx::process$new(
  "Rscript", c(".github/repro-128/server.R", variant),
  stdin = "|", stdout = "|", stderr = "|"
)
failures <- 0
send <- function(id, method, params = setNames(list(), character())) {
  msg <- jsonlite::toJSON(list(jsonrpc = "2.0", id = id, method = method, params = params), auto_unbox = TRUE)
  p$write_input(paste0(msg, "\n"))
  t0 <- Sys.time()
  while (difftime(Sys.time(), t0, units = "secs") < 60) {
    p$poll_io(1000)
    l <- p$read_output_lines()
    if (length(l)) {
      cat(sprintf("%-30s OK %6.2fs %6d chars | %s\n", paste(method, params$name), as.numeric(difftime(Sys.time(), t0, units = "secs")), nchar(l[1]), substr(l[1], 1, 100)))
      return(invisible())
    }
    if (!p$is_alive()) break
  }
  failures <<- failures + 1
  cat(sprintf("%-30s TIMED OUT (alive: %s)\n", paste(method, params$name), p$is_alive()))
}
send(1, "initialize", list(protocolVersion = "2025-06-18", capabilities = setNames(list(), character()), clientInfo = list(name = "t", version = "1")))
p$write_input('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
send(2, "tools/list")
empty <- setNames(list(), character())
if (variant == "btw") {
  send(3, "tools/call", list(name = "btw_tool_docs_help_page", arguments = list(topic = "lm", package_name = "stats", `_intent` = "x")))
} else {
  send(3, "tools/call", list(name = "big", arguments = empty))
  send(4, "tools/call", list(name = "child", arguments = empty))
  send(5, "tools/call", list(name = "child_proc", arguments = empty))
}
p$kill()
cat("---- server stderr:\n", tryCatch(p$read_error(), error = function(e) ""), "\n")
if (failures > 0) quit(status = 1)
