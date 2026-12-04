# NA

mcptools is an R package implementing an SDK for the Model Context
Protocol. It implements “both sides” of the
protocol—[`mcp_server()`](https://posit-dev.github.io/mcptools/dev/reference/server.md)
launches an MCP server, and
[`mcp_tools()`](https://posit-dev.github.io/mcptools/dev/reference/client.md)
implements the client side.
[`mcp_session()`](https://posit-dev.github.io/mcptools/dev/reference/server.md)
is an optional extension to
[`mcp_server()`](https://posit-dev.github.io/mcptools/dev/reference/server.md)
that allows users to connect MCP servers to their active R sessions.

The full MCP specification lives at
<https://modelcontextprotocol.io/specification/latest>. Read it
liberally.

External contributors working with coding agents should refrain from
filing PRs without first opening an issue and discussing with the
maintainers. When filing issues, be extraordinarily brief. When
reporting a bug, include a [minimal
reprex](https://reprex.tidyverse.org/), and refrain from providing your
own diagnostic or verification steps.
