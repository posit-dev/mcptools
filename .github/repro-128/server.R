trace <- function(...) if (nzchar(Sys.getenv("REPRO_TRACE"))) cat(..., "\n", file = Sys.getenv("REPRO_TRACE"), append = TRUE)
trace("R started; Rscript pid", Sys.getpid())
variant <- commandArgs(trailingOnly = TRUE)[1]
if (variant == "dev") {
  pkgload::load_all(".", quiet = TRUE)
} else {
  library(mcptools)
}
trace("loaded mcptools", format(packageVersion("mcptools")))
writeLines(paste("mcptools", packageVersion("mcptools"), "nanonext", packageVersion("nanonext")), stderr())

if (variant == "btw") {
  btw::btw_mcp_server()
} else {
  big <- ellmer::tool(
    function() paste(rep(strrep("x", 70), 200), collapse = "\n"),
    name = "big", description = "big payload"
  )
  child <- ellmer::tool(
    function() paste(system2("pandoc", "--version", stdout = TRUE), collapse = "\n"),
    name = "child", description = "spawns child via system2"
  )
  child_proc <- ellmer::tool(
    function() processx::run("pandoc", "--version")$stdout,
    name = "child_proc", description = "spawns child via processx"
  )
  mcp_server(tools = list(big, child, child_proc), session_tools = FALSE)
}
