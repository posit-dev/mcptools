# R as a server: Configure R-based tools with LLM-enabled apps

`mcp_server()` implements a model context protocol server with arbitrary
R functions as its tools. Optionally, calling `mcp_session()` in an
interactive R session allows those tools to execute inside of that
session.

## Usage

``` r
mcp_server(
  tools = NULL,
  ...,
  type = c("stdio", "http"),
  host = "127.0.0.1",
  port = as.integer(Sys.getenv("MCPTOOLS_PORT", "8080")),
  session_tools = TRUE
)

mcp_session()
```

## Arguments

- tools:

  Optional collection of tools to expose. Supply either a list of
  objects created by
  [`ellmer::tool()`](https://ellmer.tidyverse.org/reference/tool.html)
  or a path to an `.R` file that, when sourced, yields such a list.
  Defaults to `NULL`, which serves only the built-in session tools when
  `session_tools` is `TRUE`. Note that **tools are associated with the
  `mcp_server()`** rather than with `mcp_session()`s; to determine what
  tools are available in a session, set the `tools` argument to
  `mcp_server()`.

- ...:

  Reserved for future use; currently ignored.

- type:

  Transport type: `"stdio"` for standard input/output (default), or
  `"http"` for HTTP-based transport.

- host:

  Host to bind to when using HTTP transport. Defaults to `"127.0.0.1"`
  (localhost) for security. Ignored for stdio transport.

- port:

  Port to bind to when using HTTP transport. Defaults to the value of
  the `MCPTOOLS_PORT` environment variable, or 8080 if not set. Ignored
  for stdio transport.

- session_tools:

  Logical value whether to include the built-in session tools
  (`list_r_sessions`, `select_r_session`) that work with
  `mcp_session()`. Defaults to `TRUE`. Note that the tools to interface
  with sessions are still first routed through the `mcp_server()`.

## Value

`mcp_server()` and `mcp_session()` are both called primarily for their
side-effects.

- `mcp_server()` blocks the R process it's called in indefinitely and
  isn't intended for interactive use.

- `mcp_session()` makes the interactive R session it's called in
  available to MCP servers. It returns invisibly the nanonext socket
  used for communicating with the server. Call
  [`close()`](https://rdrr.io/r/base/connections.html) on the socket to
  stop the session.

## Configuration

### Local server (default, via stdio)

`mcp_server()` can be configured with MCP clients via the `Rscript`
command. For example, to use with Claude Desktop, paste the following in
your Claude Desktop configuration (on macOS, at
`file.edit("~/Library/Application Support/Claude/claude_desktop_config.json")`):

    {
      "mcpServers": {
        "r-mcptools": {
          "command": "Rscript",
          "args": ["-e", "mcptools::mcp_server()"]
        }
      }
    }

Or, to use with Claude Code, you might type in a terminal:

    claude mcp add -s "user" r-mcptools Rscript -e "mcptools::mcp_server()"

### Remote server (via http)

To run an HTTP server instead, use `type = "http"`:

    # Start HTTP server on default port (8080)
    mcp_server(type = "http")

    # Or specify custom host and port
    mcp_server(type = "http", host = "127.0.0.1", port = 9000)

The server will listen for HTTP POST requests containing JSON-RPC
messages.

#### HTTP request checks

Set these R options in the process that runs the HTTP server. Requests
that fail any of these checks receive HTTP 403.

- `mcptools.http_shared_secret`: A nonempty string that clients must
  send in the `Plumber-Shared-Secret` header. If this option is unset or
  empty, the server falls back to the `plumber2.sharedSecret` R option.
  If neither provides a secret, no shared secret is required.

- `mcptools.http_trusted_hosts`: A character vector of allowed `Host`
  header values. The server also accepts values from the comma-separated
  `MCPTOOLS_HTTP_TRUSTED_HOSTS` environment variable. The full header
  must match exactly, including the port if present (e.g.,
  `localhost:9000`). If the combined list is empty, the server doesn't
  check `Host`. This check does not authenticate clients.

- `mcptools.http_allowed_origins`: A character vector of additional
  allowed `Origin` header values (e.g., `https://example.com`). The
  server also accepts values from the comma-separated
  `MCPTOOLS_HTTP_ALLOWED_ORIGINS` environment variable. Requests without
  an `Origin` header and origins with a hostname of `localhost`,
  `127.0.0.1`, or `[::1]` pass this check by default. Other origins must
  match an allowed value exactly.

### Posit Connect

To deploy an HTTP MCP server to Posit Connect, add a `_server.yml` file
to the project directory:

    engine: mcptools
    tools: tools.R

The `tools` file should return a list of
[`ellmer::tool()`](https://ellmer.tidyverse.org/reference/tool.html)
objects. Deploy the project as an R API and mark it as MCP content:

    rsconnect::deployAPI(".", contentCategory = "mcp")

Use the Connect content URL with `/mcp` appended as the MCP endpoint.
For example, if the content URL is
`https://connect.example.com/content/abc123/`, use
`https://connect.example.com/content/abc123/mcp`. mcptools accepts
requests at any path, so the content URL itself also works. If you
cannot set `contentCategory = "mcp"` during deployment, set the MCP
category in Connect after deploying and set minimum processes to at
least 1.

Connect deployments run tools inside the deployed R process by default.
Session discovery with `mcp_session()` is intended for local desktop R
sessions and is disabled by default on Connect.

**mcp_server() is not intended for interactive use.**

The server interfaces with the MCP client. If you'd like tools to have
access to variables inside of an interactive R session, call
`mcp_session()` to make your R session available to the server. Place a
call to `mcptools::mcp_session()` in your `.Rprofile`, perhaps with
`usethis::edit_r_profile()`, to make every interactive R session you
start available to the server.

The server and its sessions find each other through per-user IPC sockets
on the local machine, so only sessions running as the same user on the
same host are discoverable. On Linux and macOS the sockets live in an
owner-only directory; set the `MCPTOOLS_SOCKET_DIR` environment variable
(before the package loads) to override its location.

When several sessions are available, the server connects to the session
whose working directory matches its own; clients launched inside a
project, as with Claude Code or Posit Assistant, thus connect to that
project's session. Failing that, the server connects to the only running
session, if there is exactly one. When several sessions are running and
none matches, tools execute in the server's own R process until the
client selects a session with the `select_r_session` tool.

On Windows, you may need to configure the full path to the Rscript
executable. Examples for Claude Code on WSL and Claude Desktop on
Windows are shown at
<https://github.com/posit-dev/mcptools/issues/41#issuecomment-3036617046>.

## See also

- The "R as an MCP server" vignette at
  [`vignette("server", package = "mcptools")`](https://posit-dev.github.io/mcptools/dev/articles/server.md)
  delves into further detail on setup and customization.

- These functions implement R as an MCP *server*. To use R as an MCP
  *client*, i.e. to configure tools from third-party MCP servers with
  ellmer chats, see
  [`mcp_tools()`](https://posit-dev.github.io/mcptools/dev/reference/client.md).

## Examples

``` r
# should only be run non-interactively, and will block the current R process
# once called.
if (identical(Sys.getenv("MCPTOOLS_CAN_BLOCK_PROCESS"), "true")) {
# to start a server with a tool to draw numbers from a random normal:
library(ellmer)

tool_rnorm <- tool(
  rnorm,
  "Draw numbers from a random normal distribution",
  n = type_integer("The number of observations. Must be a positive integer."),
  mean = type_number("The mean value of the distribution."),
  sd = type_number("The standard deviation of the distribution. Must be a non-negative number.")
)

mcp_server(tools = list(tool_rnorm))

# can also supply a file path as `tools`
readLines(system.file("example-ellmer-tools.R", package = "mcptools"))

mcp_server(tools = system.file("example-ellmer-tools.R", package = "mcptools"))
}

if (interactive()) {
  mcp_session()
}
```
