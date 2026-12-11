# `on_elicit` can answer with a promise in non-blocking requests

    Code
      tool_named(conn$tools_list(), "ask")()
    Condition
      Error in `call_tool()`:
      ! `on_elicit` returned a promise during a blocking request.
      i Use a non-blocking method, like `$request_async()`, to answer with a promise.

