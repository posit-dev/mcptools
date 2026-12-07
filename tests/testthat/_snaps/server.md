# check_not_interactive errors informatively

    Code
      mcp_server()
    Condition
      Error in `mcp_server()`:
      ! This function is not intended for interactive use.
      i See `mcp_server()` for instructions on configuring this function with applications

# server/discover describes the server

    Code
      cat(to_json(responses[[1]], pretty = TRUE))
    Output
      {
        "jsonrpc": "2.0",
        "id": 1,
        "result": {
          "supportedVersions": [
            "2024-11-05",
            "2025-03-26",
            "2025-06-18",
            "2025-11-25",
            "2026-07-28"
          ],
          "capabilities": {
            "tools": {
              "listChanged": false
            }
          },
          "instructions": "This provides information about a running R session.",
          "_meta": {
            "io.modelcontextprotocol/serverInfo": {
              "name": "R mcptools server",
              "version": "0.0.1"
            }
          },
          "ttlMs": 0,
          "cacheScope": "public",
          "resultType": "complete"
        }
      }

# modern requests with unsupported versions list supported versions

    Code
      cat(to_json(responses[[1]], pretty = TRUE))
    Output
      {
        "jsonrpc": "2.0",
        "id": 1,
        "error": {
          "code": -32022,
          "message": "Unsupported protocol version",
          "data": {
            "supported": [
              "2024-11-05",
              "2025-03-26",
              "2025-06-18",
              "2025-11-25",
              "2026-07-28"
            ],
            "requested": "1900-01-01"
          }
        }
      }

# modern requests must declare client capabilities

    Code
      cat(to_json(responses[[1]], pretty = TRUE))
    Output
      {
        "jsonrpc": "2.0",
        "id": 1,
        "error": {
          "code": -32602,
          "message": "Missing io.modelcontextprotocol/clientCapabilities in `_meta`"
        }
      }

# modern HTTP requests check headers against the body

    Code
      cat(res$body)
    Output
      {"jsonrpc":"2.0","id":1,"error":{"code":-32020,"message":"Header mismatch: Mcp-Name header doesn't match the request body"}}

