# The whole game: Serve and fetch an MCP tool with R

mcptools supports “both directions” of MCP. In one direction, users can
serve R functions as tools on an MCP server. In the other direction,
users can fetch tools from MCP servers as R functions. This example
shows both: deploy an R function that returns a picture to an MCP server
on Posit Connect, then connect to that server from another R session and
ask an ellmer chat to describe the picture.

## Images in tool results

The `fetch_reference_image()` tool returns an image. Save the following
as `tools.R` in a new directory:

``` r

library(ellmer)

tools <- list(
  fetch_reference_image = tool(
    function() {
      content_image_url(
        "https://simonpcouch.com/blog/2026-04-16-local-agents-2/featured.png"
      )
    },
    name = "fetch_reference_image",
    description = "Fetch the reference image."
  )
)
```

Running that function:

``` r

source("tools.R")
tools$fetch_reference_image()
```

![A brown and white Border Collie on a deck, looking attentively at the
camera, with wire railings and blurred greenery in the
background.](https://simonpcouch.com/blog/2026-04-16-local-agents-2/featured.png)

A brown and white Border Collie on a deck, looking attentively at the
camera, with wire railings and blurred greenery in the background.

To try the tool without MCP, register it directly with an ellmer chat
and ask the model what it sees. To follow along with
[`chat_claude()`](https://ellmer.tidyverse.org/reference/chat_anthropic.html),
set `ANTHROPIC_API_KEY` in your R environment.

``` r

ch <- chat_claude("Be brief.")
ch$register_tool(tools[[1]])
ch$chat("What do you see in the reference image?")
#> [...] The dog has:
#>
#> - A chocolate brown and white coat with distinctive
#>   coloring
#> - Amber/brown eyes
#> - Alert, perked ears
#> - A white blaze down the center of its face
#> - A pink/brown nose
#> - Long, fluffy fur typical of the breed
#>
#> The dog appears to be outdoors, positioned near what
#> looks like a wooden post or railing with wire fencing
#> visible in the background. There's greenery and trees
#> visible in the blurred background. The dog has an
#> attentive, intelligent expression that's characteristic
#> of Border Collies.
```

## Deploy an MCP server on Posit Connect

mcptools uses a `_server.yml` format from plumber2. To deploy an MCP
server on Posit Connect, add a `_server.yml` file alongside `tools.R`
that looks like this:

``` yaml
engine: mcptools
tools: tools.R
```

`tools.R` (or whatever you choose to name the file) defines ellmer tools
and returns them in a list. From the directory containing those two
files, run:

``` r

rsconnect::deployAPI(".", contentCategory = "mcp")
```

This deploys the tools from `tools.R` as an MCP server on Posit Connect.

## Fetch the tool in another R session

To fetch the tool from a fresh R session, save the following
configuration as `config.json`. Replace the example URL with your
Connect content URL, adding `/mcp` to the end:

``` json
{
  "mcpServers": {
    "connect": {
      "url": "https://connect.example.com/content/abc123/mcp",
      "headers": {
        "Authorization": "Key ${CONNECT_API_KEY}"
      }
    }
  }
}
```

Set `CONNECT_API_KEY` in the client R session’s environment to a Connect
API key for an account that can access the deployed content.
[`mcp_tools()`](https://posit-dev.github.io/mcptools/dev/reference/client.md)
fills in `${CONNECT_API_KEY}` when it reads the configuration, so you
don’t need to put the key itself in `config.json`.

### An aside: the same example without Connect

You can do the same thing with two R processes on your machine. In a
terminal, from the directory containing `tools.R`, start the server and
leave it running:

``` bash
Rscript -e 'mcptools::mcp_server(tools = "tools.R", type = "http", port = 8080, session_tools = FALSE)'
```

In the other R process, use this `config.json` instead. There’s no need
for `_server.yml` or a Connect API key when you’re running the server
this way.

``` json
{
  "mcpServers": {
    "local": {
      "url": "http://127.0.0.1:8080/mcp"
    }
  }
}
```

### Use the fetched tool in an ellmer chat

With either configuration, pass `config.json` to
[`mcp_tools()`](https://posit-dev.github.io/mcptools/dev/reference/client.md):

``` r

library(mcptools)
library(ellmer)

tools_fetched <- mcp_tools(config = "config.json")

class(tools_fetched[[1]])
#> [1] "ellmer::ToolDef" "function"        "S7_object"
```

Register the fetched tools with an ellmer chat. The chat can now access
the same image through the MCP server:

``` r

ch_new <- chat_claude()
ch_new$register_tools(tools_fetched)
ch_new$chat("What's in the reference image?")
#> The reference image features a **Border Collie** dog.
#> Here are some details:
#>
#> - **Coloring**: The dog has a striking **brown
#>   (chocolate) and white** coat, with a distinctive white
#>   stripe running down the center of its face.
#> - **Expression**: It has an alert and attentive look,
#>   with beautiful **amber/brown eyes**.
#> - **Tongue**: Its tongue is slightly visible, giving it a
#>   cute appearance.
#> - **Setting**: The dog appears to be on a **deck or
#>   porch**, with cable/wire railings visible, and a lush
#>   green, leafy background suggesting an outdoor, wooded
#>   area.
#> - **Accessories**: It appears to be wearing a small
#>   **collar tag**.
#>
#> Overall, it's a beautiful and expressive dog photo!
```
