# This file implements R as the _client_.

# tools ------------------------------------------------------------------------
# The connections opened by `mcp_tools()`, named by server. Each entry is:
# connection: the `McpConnection`
# call_tool: the connection's function for calling a tool
# tools: the ellmer tools from the connection
the$mcp_servers <- list()

#' R as a client: Define ellmer tools from MCP servers
#'
#' @description
#' These functions implement R as an MCP _client_, so that ellmer chats can
#' register functionality from third-party MCP servers such as those listed
#' here: <https://github.com/modelcontextprotocol/servers>.
#'
#' `mcp_tools()` fetches tools from MCP servers configured in the mcptools
#' server config file and converts them to a list of
#' tools compatible with the `$set_tools()` method of [ellmer::Chat] objects.
#'
#' @param config A single string indicating the path to the mcptools MCP servers
#' configuration file. If one is not supplied, mcptools will look for one at
#' the file path configured with the option `.mcptools_config`, falling back to
#' `file.path("~", ".config", "mcptools", "config.json")`.
#'
#' @seealso
#' This function implements R as an MCP _client_. To use R as an MCP _server_,
#' i.e. to provide apps like Claude Desktop or Claude Code with access to
#' R-based tools, see [mcp_server()].
#'
#' To work with one server directly, including its resources and prompts, see
#' [mcp_connection()].
#'
#' @section Configuration:
#'
#' mcptools uses the same .json configuration file format as Claude Desktop;
#' most MCP servers will define example .json to configure the server with
#' Claude Desktop in their README files. By default, mcptools will look to
#' `file.path("~", ".config", "mcptools", "config.json")`; you can edit that
#' file with `file.edit(file.path("~", ".config", "mcptools", "config.json"))`.
#'
#' The mcptools config file should be valid .json with an entry `mcpServers`.
#' That entry should contain named elements, each configuring either a local
#' stdio server with `command` and `args`, or a remote Streamable HTTP server
#' with `url`. Stdio MCP server processes receive an allowlisted environment
#' inherited from the current R process, plus any variables configured in
#' `env`. Configured `env` variables override inherited variables with the same
#' name. Servers that need additional environment variables should list them in
#' `env`.
#'
#' For example, to configure `mcp_tools()` with GitHub's official MCP Server
#' <https://github.com/github/github-mcp-server>, you could write the following
#' in that file:
#'
#' ```json
#' {
#'   "mcpServers": {
#'     "github": {
#'       "command": "docker",
#'       "args": [
#'         "run",
#'         "-i",
#'         "--rm",
#'         "-e",
#'         "GITHUB_PERSONAL_ACCESS_TOKEN",
#'         "ghcr.io/github/github-mcp-server"
#'       ],
#'       "env": {
#'         "GITHUB_PERSONAL_ACCESS_TOKEN": "<add_your_github_pat_here>"
#'       }
#'     }
#'   }
#' }
#' ```
#'
#' @section Connecting to remote (http) servers:
#' For remote Streamable HTTP MCP servers, configure a server with `url`.
#' Static headers can be supplied with `headers`; protocol-owned headers such
#' as `Accept`, `Content-Type`, `MCP-Session-Id`, `MCP-Protocol-Version`,
#' `Mcp-Method`, `Mcp-Name`, and `Mcp-Param-*` are managed by mcptools and
#' cannot be configured manually. Remote endpoints
#' must use HTTPS; HTTP is allowed only for loopback development servers or for
#' explicit unsafe opt-out with `allow_http`.
#'
#' When no static `Authorization` header is configured and the server answers an
#' unauthenticated request with a `401` OAuth challenge, mcptools automatically
#' runs the OAuth authorization-code flow, opening a browser for sign-in. Tokens
#' are cached and refreshed, so the browser step happens only until a cached
#' token expires. An `oauth` block is optional and only needed to override the
#' defaults described below.
#'
#' Remote server entries support these fields:
#'
#' * `url`: the Streamable HTTP MCP endpoint.
#' * `headers`: named static headers. Values may use `${ENVVAR}` interpolation.
#' * `timeout`: a number of seconds for the overall HTTP request timeout.
#' * `allow_http`: allow credentialed non-loopback HTTP endpoints.
#' * `ignore_tools`: tool names or `*` wildcards to hide and block.
#' * `oauth`: OAuth settings.
#' * `capabilities`: client capabilities sent in `initialize`, or with each
#'   request to servers on the 2026-07-28 MCP release. A host that
#'   renders MCP Apps would declare `{"extensions":
#'   {"io.modelcontextprotocol/ui": {"mimeTypes": ["text/html;profile=mcp-app"]}}}`.
#'   Stdio server entries accept it too.
#'
#' OAuth settings may include `authorization_server`, `resource`, `scope` with
#' `scope_mode = "override"`, `client_info`, `manual_client_info`,
#' `client_metadata`, `redirect_uri` or `callback_host`/`callback_port`/
#' `callback_path`, `cache_dir`, and `allow_http`. mcptools supports OAuth 2.1
#' with PKCE: it discovers the authorization server from the protected-resource
#' metadata advertised in a `401` challenge, registers a client dynamically when
#' the server supports it, and caches tokens (refreshing them automatically).
#'
#' Remote HTTP requests use httr2 and curl. Proxy and corporate CA settings
#' should generally use the standard curl environment variables, such as
#' `HTTPS_PROXY`, `NO_PROXY`, `SSL_CERT_FILE`, and `CURL_CA_BUNDLE`. Stdio
#' server processes inherit these variables through mcptools' default
#' environment allowlist.
#'
#' ```json
#' {
#'   "mcpServers": {
#'     "remote-example": {
#'       "url": "https://remote.mcp.server/mcp",
#'       "timeout": 30,
#'       "headers": {
#'         "Authorization": "Bearer ${REMOTE_MCP_TOKEN}"
#'       }
#'     }
#'   }
#' }
#' ```
#'
#' @returns
#' `mcp_tools()` returns a list of ellmer tools that can be passed directly
#' to the `$set_tools()` method of an [ellmer::Chat] object. If the file at
#' `config` doesn't exist, an error.
#'
#' Each tool's `annotations` hold the server's title and hints, named as in
#' [ellmer::tool_annotations()], the tool's `_meta` as
#' `annotations[["_meta"]]`, and the name of the server it came from as
#' `annotations$mcp_server`. Servers that don't advertise the tools capability
#' contribute no tools. A result's `_meta` fields are merged into the
#' [ellmer::ContentToolResult]'s `extra`, which the model doesn't see, so a
#' server can set `_meta.display` to customize how shinychat shows the result.
#'
#' @examples
#' # setup
#' config_file <- tempfile(fileext = "json")
#' file.create(config_file)
#'
#' # usually, `config` would be a persistent, user-level
#' # configuration file for a set of MCP server
#' mcp_tools(config = config_file)
#'
#' # teardown
#' file.remove(config_file)
#'
#'
#' @name client
#' @aliases mcp_client
#' @export
mcp_tools <- function(config = NULL) {
  if (is.null(config)) {
    config <- mcp_client_config()
  }

  config <- read_mcp_config(config)
  if (length(config) == 0) {
    return(list())
  }

  for (i in seq_along(config)) {
    config_i <- config[[i]]
    name_i <- names(config)[i]

    add_mcp_server(config = config_i, name = name_i)
  }

  servers_as_ellmer_tools()
}

mcp_client_config <- function() {
  getOption(
    ".mcptools_config",
    default = default_mcp_client_config()
  )
}

default_mcp_client_config <- function() {
  file.path("~", ".config", "mcptools", "config.json")
}

read_mcp_config <- function(config, call = caller_env()) {
  if (!file.exists(config)) {
    error_no_mcp_config(call = call)
  }

  config_lines <- readLines(config)
  if (length(config_lines) == 0) {
    return(list())
  }

  tryCatch(
    {
      config <- jsonlite::fromJSON(config_lines)
    },
    error = function(e) {
      cli::cli_abort(
        c(
          "Configuration processing failed",
          i = "The configuration file {.arg config} must be valid JSON."
        ),
        call = call,
        parent = e
      )
    }
  )

  if (!"mcpServers" %in% names(config)) {
    cli::cli_abort(
      c(
        "Configuration processing failed.",
        i = "{.arg config} must have a top-level {.field mcpServers} entry."
      ),
      call = call
    )
  }

  servers <- config$mcpServers

  # `capabilities` is sent to the server as written, so re-read it without
  # simplification to keep one-element arrays as arrays.
  raw_servers <- jsonlite::fromJSON(
    config_lines,
    simplifyVector = FALSE
  )$mcpServers
  for (name in names(servers)) {
    if (!is.null(raw_servers[[name]]$capabilities)) {
      servers[[name]]$capabilities <- raw_servers[[name]]$capabilities
    }
  }

  servers
}

error_no_mcp_config <- function(call) {
  cli::cli_abort(
    c(
      "The mcptools MCP client configuration file does not exist.",
      i = "Supply a non-NULL file {.arg config} or create a file at the default
           configuration location {.file {default_mcp_client_config()}}."
    ),
    call = call
  )
}

add_mcp_server <- function(config, name, call = caller_env()) {
  if (name %in% names(the$mcp_servers)) {
    the$mcp_servers[[name]]$connection$close()
  }

  connection <- McpConnection$new(
    config,
    name = name,
    registered = TRUE,
    call = call
  )

  tools <- list()
  if ("tools" %in% names(connection$capabilities)) {
    tools <- connection$tools_list()
  }
  the$mcp_servers[[name]]$tools <- tools

  the$mcp_servers[[name]]
}

# Starts a transport for one server's config and connects to the server.
# `callbacks` are the functions described in `mcp_connection()`.
mcp_transport_open <- function(
  config,
  callbacks = list(),
  call = caller_env()
) {
  transport <- mcp_transport(config, call = call)
  transport$capabilities <- mcp_config_capabilities(
    config$capabilities,
    call = call
  )
  transport$callbacks <- callbacks
  if (!is.null(callbacks$on_elicit)) {
    transport$capabilities$elicitation <- transport$capabilities$elicitation %||%
      list(form = named_list(), url = named_list())
  }

  if (identical(transport$type, "stdio")) {
    process <- transport$process
    the$server_processes <- c(
      the$server_processes,
      list2(
        !!paste0(
          c(config$command, config$args %||% ""),
          collapse = " "
        ) := process
      )
    )
  }

  # Fail gracefully if the process failed on startup (#82)
  tryCatch(
    mcp_transport_connect(transport, call = call),
    error = function(e) {
      if (
        identical(transport$type, "stdio") &&
          # NULL when the process is still alive, e.g. slow to respond
          isTRUE(process$get_exit_status() %in% c(1L, 2L))
      ) {
        cli::cli_abort(
          c(
            "The command {.code {config$command}} failed with the following error:",
            "x" = "{paste0(mcp_process_error_lines(process), collapse = '. ')}"
          ),
          call = call
        )
      }

      cnd_signal(e)
    }
  )

  transport
}

# transports -------------------------------------------------------------------
mcp_transport <- function(config, call = caller_env()) {
  if (!is.null(config$url)) {
    return(mcp_transport_http(config, call = call))
  }

  mcp_transport_stdio(config, call = call)
}

mcp_transport_stdio <- function(config, call = caller_env()) {
  if (is.null(config$command)) {
    cli::cli_abort(
      c(
        "MCP server configuration failed.",
        i = "Each server must have either {.field url} or {.field command}."
      ),
      call = call
    )
  }

  timeout <- mcp_config_timeout(config$timeout %||% NULL, call = call)

  process <- processx::process$new(
    command = Sys.which(config$command),
    args = config$args %||% character(),
    env = mcp_server_env(config),
    stdin = "|",
    stdout = "|",
    # A file rather than a pipe: nothing reads stderr while the server runs,
    # and a server that fills the pipe blocks until it's read.
    stderr = tempfile("mcptools-stderr-", fileext = ".log")
  )

  rlang::env(
    type = "stdio",
    process = process,
    timeout = timeout,
    protocol_version = NULL,
    next_id = 1L,
    pending = list(),
    callbacks = list()
  )
}

mcp_transport_http <- function(config, call = caller_env()) {
  if (!is_string(config$url)) {
    cli::cli_abort(
      c(
        "MCP HTTP server configuration failed.",
        i = "{.field url} must be a single string."
      ),
      call = call
    )
  }

  oauth <- mcp_config_oauth(config, call = call)
  # the conflict check keys on explicitly configured oauth: since OAuth now
  # auto-engages on a 401, `oauth` is always populated and can't stand in for it.
  headers <- mcp_config_headers(
    config$headers %||% list(),
    oauth = config$oauth %||% list(),
    call = call
  )
  allow_http <- mcp_config_allow_http(config, call = call)
  timeout <- mcp_config_timeout(config$timeout %||% NULL, call = call)

  mcp_validate_http_endpoint_security(
    config$url,
    allow_http = allow_http,
    call = call
  )

  rlang::env(
    type = "http",
    process = NULL,
    url = config$url,
    headers = headers,
    timeout = timeout,
    allow_http = allow_http,
    oauth = oauth,
    session_id = NULL,
    protocol_version = NULL,
    next_id = 1L,
    pending = list(),
    callbacks = list(),
    tool_param_headers = list(),
    http_request_active = FALSE,
    oauth_metadata = NULL,
    oauth_client_info = NULL,
    oauth_scope = NULL,
    oauth_token = NULL,
    oauth_cache_key = NULL
  )
}

mcp_transport_request <- function(transport, message, call = caller_env()) {
  if (identical(transport$type, "http")) {
    return(mcp_transport_http_send(
      transport,
      message,
      expect_response = TRUE,
      call = call
    ))
  }

  mcp_transport_stdio_send(
    transport,
    message,
    expect_response = TRUE,
    call = call
  )
}

mcp_transport_notify <- function(transport, message, call = caller_env()) {
  if (identical(transport$type, "http")) {
    return(mcp_transport_http_send(
      transport,
      message,
      expect_response = FALSE,
      call = call
    ))
  }

  mcp_transport_stdio_send(transport, message, expect_response = FALSE)
}

mcp_transport_close <- function(transport, call = caller_env()) {
  mcp_cancel_requests(transport, mcp_closed_error(call = NULL), notify = FALSE)
  transport$closed <- TRUE
  transport$listen <- NULL
  mcp_transport_cancel_streams(transport)

  if (identical(transport$type, "http")) {
    return(mcp_transport_http_close(transport, call = call))
  }

  mcp_transport_stdio_close(transport)
}

# requests ---------------------------------------------------------------------
# Send a request on a connected transport and return the reply. Requests to
# servers on the 2026-07-28 release or later carry the protocol version and
# client details in `_meta`; over HTTP, the transport mirrors them into headers.
mcp_request <- function(transport, method, params = NULL, call = caller_env()) {
  for (round in seq_len(mcp_max_input_rounds)) {
    response <- mcp_request_once(transport, method, params, call = call)
    if (!identical(response$result$resultType, "input_required")) {
      mcp_check_result_type(response, call = call)
      return(response)
    }

    params <- mcp_input_retry_params(
      transport,
      params,
      response$result,
      call = call
    )
  }

  mcp_abort_input_rounds(call = call)
}

mcp_request_once <- function(transport, method, params, call = caller_env()) {
  message <- mcp_message(transport, method, params)
  mcp_track_progress(transport, message)
  blocking <- transport$blocking
  transport$blocking <- TRUE
  on.exit(
    {
      mcp_untrack_progress(transport, message)
      transport$blocking <- blocking
    },
    add = TRUE
  )

  response <- tryCatch(
    mcp_transport_request(transport, message, call = call),
    interrupt = function(cnd) {
      mcp_transport_cancel(transport, message, call = call)
      stop(cnd)
    }
  )

  response
}

mcp_message <- function(
  transport,
  method,
  params = NULL,
  version = transport$protocol_version
) {
  id <- mcp_next_id(transport)
  meta <- params[["_meta"]] %||% named_list()

  if (is_modern_protocol_version(version)) {
    meta[[meta_protocol_version]] <- version
    meta[[meta_client_capabilities]] <- transport$capabilities %||% named_list()
    meta[[meta_client_info]] <- mcp_client_info()
  }

  # Request ids are unique among active requests, as progress tokens must be.
  if (
    !is.null(transport$callbacks$on_progress) &&
      !method %in% c("server/discover", "subscriptions/listen")
  ) {
    meta$progressToken <- id
  }

  if (length(meta) > 0) {
    params <- params %||% named_list()
    params[["_meta"]] <- meta
  }

  drop_nulls(list(
    jsonrpc = "2.0",
    id = id,
    method = method,
    params = params
  ))
}

mcp_next_id <- function(transport) {
  id <- transport$next_id %||% 1L
  transport$next_id <- id + 1L
  id
}

mcp_client_info <- function() {
  list(
    name = "mcptools",
    version = as.character(utils::packageVersion("mcptools"))
  )
}

mcp_check_result_type <- function(response, call = caller_env()) {
  result_type <- response$result$resultType
  if (is.null(result_type) || identical(result_type, "complete")) {
    return(invisible(response))
  }

  cli::cli_abort(
    "The MCP server returned a result of unknown type {.val {result_type}}.",
    call = call
  )
}

mcp_transport_cancel <- function(transport, request, call = caller_env()) {
  # Modern HTTP servers treat the closed response stream as the cancellation.
  if (
    identical(transport$type, "http") &&
      is_modern_protocol_version(transport$protocol_version)
  ) {
    return(FALSE)
  }

  tryCatch(
    {
      mcp_transport_notify(
        transport,
        mcp_request_cancelled(
          request$id,
          reason = "User interrupted the request."
        ),
        call = call
      )
      TRUE
    },
    error = function(err) FALSE
  )
}

# config -----------------------------------------------------------------------
mcp_config_headers <- function(headers, oauth = list(), call = caller_env()) {
  if (length(headers) == 0) {
    return(character())
  }

  headers <- unlist(headers, use.names = TRUE)

  if (is.null(names(headers)) || any(!nzchar(names(headers)))) {
    cli::cli_abort(
      c(
        "MCP HTTP server configuration failed.",
        i = "{.field headers} must be a named object."
      ),
      call = call
    )
  }

  header_names <- names(headers)
  reserved_headers <- c(
    "accept",
    "content-type",
    "mcp-session-id",
    "mcp-protocol-version",
    "mcp-method",
    "mcp-name"
  )
  reserved <- (tolower(header_names) %in% reserved_headers) |
    startsWith(tolower(header_names), "mcp-param-")

  if (any(reserved)) {
    reserved_header <- header_names[reserved][[1]]
    cli::cli_abort(
      c(
        "MCP HTTP server configuration failed.",
        i = "{.field headers.{reserved_header}} is managed by mcptools and cannot be configured manually."
      ),
      call = call
    )
  }

  if (
    any(tolower(header_names) == "authorization") &&
      length(oauth) > 0 &&
      !isTRUE(oauth$allow_authorization_header)
  ) {
    cli::cli_abort(
      c(
        "MCP HTTP server configuration failed.",
        i = "{.field headers.Authorization} and {.field oauth} both configure authorization.",
        i = "Remove one of them or set {.field oauth.allow_authorization_header} to {.code true}."
      ),
      call = call
    )
  }

  headers <- vapply(
    as.character(headers),
    mcp_interpolate_env,
    character(1),
    call = call
  )
  names(headers) <- header_names
  headers
}

mcp_config_allow_http <- function(config, call = caller_env()) {
  allow_http <- config$allow_http %||%
    config$oauth$allow_http %||%
    FALSE

  if (
    !is.logical(allow_http) || length(allow_http) != 1L || is.na(allow_http)
  ) {
    cli::cli_abort(
      c(
        "MCP HTTP server configuration failed.",
        i = "{.field allow_http} must be {.code true} or {.code false}."
      ),
      call = call
    )
  }

  isTRUE(allow_http)
}

mcp_config_timeout <- function(timeout, call = caller_env()) {
  if (is.null(timeout)) {
    return(NULL)
  }

  if (
    !is.numeric(timeout) ||
      length(timeout) != 1L ||
      is.na(timeout) ||
      timeout <= 0
  ) {
    cli::cli_abort(
      c(
        "MCP HTTP server configuration failed.",
        i = "{.field timeout} must be a single positive number of seconds."
      ),
      call = call
    )
  }

  timeout
}

mcp_validate_http_endpoint_security <- function(
  url,
  allow_http = FALSE,
  call = caller_env()
) {
  parsed <- url_parse_or_null(url)
  if (is.null(parsed) || is.null(parsed$scheme) || is.null(parsed$hostname)) {
    return(invisible(TRUE))
  }

  scheme <- tolower(parsed$scheme)
  host <- tolower(parsed$hostname)

  if (!identical(scheme, "http")) {
    return(invisible(TRUE))
  }

  if (mcp_oauth_is_loopback_host(host) || isTRUE(allow_http)) {
    return(invisible(TRUE))
  }

  # a bare `url` can receive an OAuth bearer token once we auto-engage on a 401,
  # so every remote plaintext endpoint is treated as credentialed
  cli::cli_abort(
    c(
      "MCP HTTP server configuration failed.",
      i = "Credentialed remote MCP endpoints must use HTTPS unless {.field allow_http} is {.code true}.",
      i = "Endpoint: {.url {url}}."
    ),
    call = call
  )
}

mcp_interpolate_env <- function(x, call = caller_env()) {
  matches <- gregexpr(
    "\\$\\{([A-Za-z_][A-Za-z0-9_]*)\\}",
    x,
    perl = TRUE
  )[[1]]

  if (identical(matches[[1]], -1L)) {
    return(x)
  }

  tokens <- regmatches(x, list(matches))[[1]]
  vars <- sub("^\\$\\{", "", sub("\\}$", "", tokens))
  values <- Sys.getenv(vars, unset = NA_character_)

  if (any(is.na(values))) {
    cli::cli_abort(
      c(
        "MCP server configuration failed.",
        i = "Environment variable {.envvar {vars[is.na(values)][[1]]}} is not set."
      ),
      call = call
    )
  }

  for (i in seq_along(tokens)) {
    x <- gsub(tokens[[i]], values[[i]], x, fixed = TRUE)
  }

  x
}

mcp_config_interpolate_env <- function(x, call = caller_env()) {
  if (is.character(x)) {
    return(vapply(
      x,
      mcp_interpolate_env,
      character(1),
      call = call,
      USE.NAMES = FALSE
    ))
  }

  if (is.list(x)) {
    return(lapply(x, mcp_config_interpolate_env, call = call))
  }

  x
}

mcp_config_oauth <- function(config, call = caller_env()) {
  # defaults are always populated, even without an `oauth` block, so that OAuth
  # auto-engages on a 401 whenever no static Authorization header is configured.
  oauth <- mcp_config_interpolate_env(config$oauth %||% list(), call = call)

  scope <- oauth$scope %||% NULL
  scope_mode <- oauth$scope_mode %||% NULL
  if (!is.null(scope) && !identical(scope_mode, "override")) {
    cli::cli_abort(
      c(
        "MCP OAuth configuration failed.",
        i = "{.field oauth.scope} is only supported when {.field oauth.scope_mode} is {.val override}."
      ),
      call = call
    )
  }

  # the resource indicator defaults to the server URL when not configured
  resource <- oauth$resource %||% config$url %||% NULL
  if (!is.null(resource)) {
    resource <- mcp_oauth_resource(resource, call = call)
  }

  oauth <- named_list(
    authorization_server = oauth$authorization_server %||% NULL,
    resource = resource,
    scope = scope,
    scope_mode = scope_mode,
    client_info = oauth$client_info %||% NULL,
    manual_client_info = oauth$manual_client_info %||% NULL,
    client_metadata = oauth$client_metadata %||% NULL,
    allow_authorization_header = oauth$allow_authorization_header %||% NULL,
    redirect_uri = oauth$redirect_uri %||% NULL,
    callback_host = oauth$callback_host %||% "localhost",
    callback_port = mcp_config_oauth_callback_port(
      oauth$callback_port %||% 1410L,
      call = call
    ),
    callback_path = oauth$callback_path %||% "/oauth/callback",
    cache_dir = oauth$cache_dir %||%
      file.path(tools::R_user_dir("mcptools", "cache"), "oauth")
  )

  mcp_validate_oauth_redirect_uri(mcp_oauth_redirect_uri(oauth), call = call)
  oauth
}

mcp_config_oauth_callback_port <- function(callback_port, call = caller_env()) {
  callback_port <- unlist(callback_port, use.names = FALSE)[[1]]
  if (
    !is.numeric(callback_port) ||
      is.na(callback_port) ||
      callback_port != as.integer(callback_port) ||
      callback_port < 1L ||
      callback_port > 65535L
  ) {
    cli::cli_abort(
      c(
        "MCP OAuth configuration failed.",
        i = "{.field oauth.callback_port} must be an integer TCP port between 1 and 65535."
      ),
      call = call
    )
  }

  as.integer(callback_port)
}

mcp_config_capabilities <- function(capabilities, call = caller_env()) {
  if (length(capabilities) == 0) {
    return(named_list())
  }

  if (!is.list(capabilities) || !is_named(capabilities)) {
    cli::cli_abort(
      c(
        "MCP server configuration failed.",
        i = "{.field capabilities} must be a JSON object."
      ),
      call = call
    )
  }

  capabilities
}

# connecting -------------------------------------------------------------------
# Servers on the 2026-07-28 release answer `server/discover`; older servers
# need the `initialize` handshake instead. Probing with `server/discover` first
# means servers supporting both releases are spoken to with the newer one.
mcp_transport_connect <- function(transport, call = caller_env()) {
  version <- latest_modern_protocol_version

  # A second attempt happens only when an unsupported-version error names a
  # modern version both sides support.
  for (attempt in 1:2) {
    response <- mcp_transport_discover(transport, version, call = call)

    supported <- mcp_unsupported_version_list(response)
    retry <- mcp_newest_modern_version(supported)
    if (!is.null(retry) && attempt == 1) {
      version <- retry
      next
    }

    if (!is.null(supported) && !any(supported %in% legacy_protocol_versions)) {
      cli::cli_abort(
        c(
          "The MCP server doesn't support any protocol version mcptools supports.",
          i = "Server versions: {.val {supported}}.",
          i = "mcptools versions: {.val {supported_protocol_versions}}."
        ),
        call = call
      )
    }
    if (is.null(supported) && mcp_is_modern_error(response)) {
      mcp_abort_jsonrpc_error(response$error, call = call)
    }

    # Some servers answer `server/discover` but list only legacy versions.
    discovered <- mcp_newest_modern_version(response$result$supportedVersions)
    if (!is.null(discovered)) {
      return(mcp_transport_store_discover(transport, response, discovered))
    }

    response <- mcp_transport_request(
      transport,
      mcp_request_initialize(
        id = mcp_next_id(transport),
        capabilities = transport$capabilities %||% named_list()
      ),
      call = call
    )

    # A slow-starting modern server can answer the probe after it timed out,
    # and then reject the handshake.
    retry <- mcp_newest_modern_version(mcp_unsupported_version_list(response))
    if (!is.null(retry) && attempt == 1) {
      version <- retry
      next
    }

    mcp_transport_store_initialize(transport, response, call = call)
    mcp_transport_notify(transport, mcp_request_initialized(), call = call)
    return(invisible(transport))
  }
}

mcp_newest_modern_version <- function(versions) {
  common <- intersect(modern_protocol_versions, unlist(versions))
  if (length(common) == 0) {
    return(NULL)
  }

  common[[length(common)]]
}

# Returns the reply to `server/discover`, or `NULL` for an HTTP 4xx without a
# JSON-RPC error or no reply on stdio.
mcp_transport_discover <- function(transport, version, call = caller_env()) {
  message <- mcp_message(transport, "server/discover", version = version)

  if (identical(transport$type, "stdio")) {
    # Some older servers never reply to requests sent before the handshake.
    return(mcp_transport_stdio_send(
      transport,
      message,
      timeout = min(transport$timeout %||% Inf, mcp_stdio_discover_timeout)
    ))
  }

  tryCatch(
    mcp_transport_request(transport, message, call = call),
    mcptools_http_client_error = function(err) NULL
  )
}

mcp_stdio_discover_timeout <- 10

# The versions listed in an unsupported-version error, or `NULL` for any
# other reply.
mcp_unsupported_version_list <- function(response) {
  if (!isTRUE(response$error$code == -32022)) {
    return(NULL)
  }

  as.character(unlist(response$error$data$supported))
}

# Errors only servers on the 2026-07-28 release or later send. Any other error
# means the server predates it.
mcp_is_modern_error <- function(response) {
  isTRUE(response$error$code %in% c(-32020L, -32021L, -32022L))
}

mcp_transport_store_discover <- function(transport, response, version) {
  result <- response$result
  transport$protocol_version <- version
  transport$server <- list(
    info = result[["_meta"]][[meta_server_info]],
    capabilities = result$capabilities,
    instructions = result$instructions
  )

  invisible(transport)
}

mcp_transport_store_initialize <- function(
  transport,
  response,
  call = caller_env()
) {
  if (!is.null(response$error)) {
    msg <- response$error$message
    cli::cli_abort(
      c(
        "MCP initialize failed.",
        if (!is.null(msg)) c(i = "Server message: {msg}.")
      ),
      call = call
    )
  }

  if (is.null(response$result)) {
    cli::cli_abort(
      "MCP initialize returned no result.",
      call = call
    )
  }

  protocol_version <- response$result$protocolVersion %||%
    latest_legacy_protocol_version

  if (!protocol_version %in% legacy_protocol_versions) {
    cli::cli_abort(
      c(
        "MCP server negotiated an unsupported protocol version.",
        i = "Server version: {.val {protocol_version}}.",
        i = "Supported versions: {.val {legacy_protocol_versions}}."
      ),
      call = call
    )
  }

  transport$protocol_version <- protocol_version
  transport$server <- list(
    info = response$result$serverInfo,
    capabilities = response$result$capabilities,
    instructions = response$result$instructions
  )
  invisible(transport)
}

# Sends a paginated list request, e.g. `tools/list`, and combines the `field`
# entries of each page's result.
mcp_request_list_all <- function(
  transport,
  method,
  field,
  call = caller_env()
) {
  items <- list()
  next_cursor <- NULL
  max_pages <- mcp_tools_list_max_pages()

  for (page in seq_len(max_pages)) {
    params <- if (!is.null(next_cursor)) list(cursor = next_cursor)
    response <- mcp_request(transport, method, params, call = call)

    if (!is.null(response$error)) {
      msg <- response$error$message
      cli::cli_abort(
        c(
          "MCP {method} failed.",
          if (!is.null(msg)) c(i = "Server message: {msg}.")
        ),
        call = call
      )
    }

    items <- c(items, response$result[[field]] %||% list())
    next_cursor <- response$result$nextCursor

    if (is.null(next_cursor) || !nzchar(next_cursor)) {
      break
    }

    if (page == max_pages) {
      cli::cli_warn(c(
        "MCP server returned more than {max_pages} pages for {.field {method}}; \\
         stopping pagination and using the results collected so far.",
        i = "Set the {.envvar MCPTOOLS_TOOLS_LIST_MAX_PAGES} environment \\
             variable to raise the cap."
      ))
    }
  }

  items
}

mcp_tools_list_max_pages <- function() {
  max_pages <- suppressWarnings(
    as.integer(Sys.getenv("MCPTOOLS_TOOLS_LIST_MAX_PAGES", "100"))
  )
  if (is.na(max_pages) || max_pages < 1L) 100L else max_pages
}

mcp_ignore_tools <- function(ignore_tools = character(), call = caller_env()) {
  if (length(ignore_tools) == 0) {
    return(character())
  }

  ignore_tools <- unlist(ignore_tools, use.names = FALSE)
  if (!is.character(ignore_tools)) {
    cli::cli_abort(
      c(
        "MCP server configuration failed.",
        i = "{.field ignore_tools} must be a character vector."
      ),
      call = call
    )
  }

  ignore_tools
}

mcp_filter_tools <- function(
  tools,
  ignore_tools = character(),
  call = caller_env()
) {
  ignore_tools <- mcp_ignore_tools(ignore_tools, call = call)
  if (length(ignore_tools) == 0) {
    return(tools)
  }

  tools[
    !vapply(
      tools,
      function(tool) mcp_tool_ignored(tool$name, ignore_tools),
      logical(1)
    )
  ]
}

mcp_tool_ignored <- function(tool, ignore_tools = character()) {
  if (length(ignore_tools) == 0) {
    return(FALSE)
  }

  any(vapply(
    ignore_tools,
    function(pattern) {
      grepl(mcp_ignore_tool_pattern_regex(pattern), tool, ignore.case = TRUE)
    },
    logical(1)
  ))
}

mcp_ignore_tool_pattern_regex <- function(pattern) {
  escaped <- gsub("([\\^$.|?+(){}\\[\\]\\\\])", "\\\\\\1", pattern, perl = TRUE)
  paste0("^", gsub("*", ".*", escaped, fixed = TRUE), "$")
}

mcp_server_env <- function(config) {
  env <- mcp_inherited_env()

  if ("env" %in% names(config)) {
    configured <- unlist(config$env, use.names = TRUE)
    env[names(configured)] <- configured
  }

  env
}

mcp_inherited_env <- function() {
  env <- Sys.getenv(mcp_inherited_env_vars(), unset = NA_character_)
  env <- env[!is.na(env)]
  # Skip exported bash functions, which can trigger shellshock-style behavior.
  env[!startsWith(env, "()")]
}

mcp_process_error_lines <- function(process) {
  lines <- readLines(process$get_error_file(), warn = FALSE)
  lines[!grepl("^Ran [0-9]+/[0-9]+ deferred expressions$", lines)]
}

mcp_inherited_env_vars <- function() {
  platform_vars <- if (identical(.Platform$OS.type, "windows")) {
    c(
      "APPDATA",
      "HOMEDRIVE",
      "HOMEPATH",
      "LOCALAPPDATA",
      "PATH",
      "PATHEXT",
      "PROCESSOR_ARCHITECTURE",
      "SYSTEMDRIVE",
      "SYSTEMROOT",
      "TEMP",
      "TMP",
      "USERNAME",
      "USERPROFILE",
      "WINDIR"
    )
  } else {
    c("HOME", "LOGNAME", "PATH", "SHELL", "TERM", "TMPDIR", "USER")
  }

  unique(c(
    platform_vars,
    "R_HOME",
    "R_LIBS",
    "R_LIBS_USER",
    "R_LIBS_SITE",
    "R_PROFILE",
    "R_PROFILE_USER",
    "R_ENVIRON",
    "R_ENVIRON_USER",
    "R_USER",
    "TZ",
    "LANG",
    "LC_ALL",
    "LC_COLLATE",
    "LC_CTYPE",
    "LC_MESSAGES",
    "LC_MONETARY",
    "LC_NUMERIC",
    "LC_TIME",
    "LC_ADDRESS",
    "LC_IDENTIFICATION",
    "LC_MEASUREMENT",
    "LC_NAME",
    "LC_PAPER",
    "LC_TELEPHONE",
    "HTTP_PROXY",
    "HTTPS_PROXY",
    "NO_PROXY",
    "http_proxy",
    "https_proxy",
    "no_proxy",
    "SSL_CERT_FILE",
    "SSL_CERT_DIR",
    "CURL_CA_BUNDLE",
    "REQUESTS_CA_BUNDLE",
    "NODE_EXTRA_CA_CERTS",
    "JAVA_HOME"
  ))
}

# ellmer tools -----------------------------------------------------------------
servers_as_ellmer_tools <- function() {
  unname(unlist(
    lapply(the$mcp_servers, function(server) server$tools),
    recursive = FALSE
  ))
}

# `call_tool` is a function of a tool name and a list of arguments that sends
# `tools/call` and converts the result.
mcp_tools_as_ellmer <- function(tools, server, call_tool) {
  tools_out <- list()
  for (i in seq_along(tools)) {
    tool <- tools[[i]]
    tool_arguments <- as_ellmer_types(tool)
    annotations <- mcp_tool_annotations_as_ellmer(tool)
    annotations$mcp_server <- server
    tools_out[[i]] <- ellmer::tool(
      fun = tool_ref(
        call_tool = call_tool,
        tool = tool$name,
        arguments = names(tool_arguments)
      ),
      # optional in MCP, but required by ellmer
      description = tool$description %||% "",
      arguments = tool_arguments,
      name = tool$name,
      annotations = annotations
    )
  }

  tools_out
}

# Server annotations in ellmer's naming, plus the tool's `_meta`, which hosts
# read for extensions such as MCP Apps (`_meta$ui$resourceUri`). Malformed
# hints are dropped rather than raised; they're only hints.
mcp_tool_annotations_as_ellmer <- function(tool) {
  annotations <- tool$annotations %||% list()
  hint_names <- c(
    readOnlyHint = "read_only_hint",
    destructiveHint = "destructive_hint",
    idempotentHint = "idempotent_hint",
    openWorldHint = "open_world_hint"
  )

  out <- list()
  title <- tool$title %||% annotations$title
  if (is_string(title)) {
    out$title <- title
  }
  for (hint in names(hint_names)) {
    value <- annotations[[hint]]
    if (is.logical(value) && length(value) == 1 && !is.na(value)) {
      out[[hint_names[[hint]]]] <- value
    }
  }
  if (length(tool[["_meta"]]) > 0) {
    out[["_meta"]] <- tool[["_meta"]]
  }

  out
}

as_ellmer_types <- function(tool) {
  properties <- tool$inputSchema$properties
  required_fields <- tool$inputSchema$required
  defs <- tool$inputSchema[intersect(
    c("$defs", "definitions"),
    names(tool$inputSchema)
  )]

  result <- list()
  for (prop_name in names(properties)) {
    prop_def <- properties[[prop_name]]
    # Each property becomes its own schema, so carry along the definitions
    # that its `$ref`s point to.
    if (
      length(defs) > 0 &&
        is.list(prop_def) &&
        grepl('"$ref"', to_json(prop_def), fixed = TRUE)
    ) {
      prop_def <- c(prop_def, defs[setdiff(names(defs), names(prop_def))])
    }

    result[[prop_name]] <- as_ellmer_type(
      prop_name,
      prop_def,
      required_fields
    )
  }

  result
}

as_ellmer_type <- function(prop_name, prop_def, required_fields = character()) {
  type <- prop_def$type
  description <- prop_def$description
  is_required <- prop_name %in% required_fields

  schema_type <- as_ellmer_type_from_schema(prop_def, is_required)
  if (!is.null(schema_type)) {
    return(schema_type)
  }

  if (length(type) == 0) {
    return(NULL)
  }

  switch(
    type,
    "string" = ellmer::type_string(
      description = description,
      required = is_required
    ),
    "number" = ellmer::type_number(
      description = description,
      required = is_required
    ),
    "integer" = ellmer::type_integer(
      description = description,
      required = is_required
    ),
    "boolean" = ellmer::type_boolean(
      description = description,
      required = is_required
    ),
    "array" = {
      if (!is.null(prop_def$items)) {
        items_type <- as_ellmer_type("", prop_def$items, required_fields)
        ellmer::type_array(
          description = description,
          items = items_type,
          required = is_required
        )
      } else {
        ellmer::type_array(
          description = description,
          items = ellmer::type_string(),
          required = is_required
        )
      }
    },
    "object" = {
      if (!is.null(prop_def$properties)) {
        obj_args <- list(.description = description, .required = is_required)
        for (obj_prop_name in names(prop_def$properties)) {
          obj_args[[obj_prop_name]] <- as_ellmer_type(
            obj_prop_name,
            prop_def$properties[[obj_prop_name]],
            required_fields
          )
        }
        do.call(ellmer::type_object, obj_args)
      } else {
        ellmer::type_object(.description = description, .required = is_required)
      }
    },
    ellmer::type_string(description = description, required = is_required)
  )
}

as_ellmer_type_from_schema <- function(prop_def, required) {
  tryCatch(
    {
      res <- ellmer::type_from_schema(text = to_json(prop_def))
      if (inherits(res, "ellmer::Type")) {
        res@required <- required
      }
      res
    },
    error = function(err) NULL
  )
}

# the output of this function is the function that the ellmer tool will
# reference. it has the "right" argument formals and carries along the tool
# it's associated with; when the outputted function is called, it just
# passes the supplied arguments to `call_tool`
tool_ref <- function(call_tool, tool, arguments) {
  f <- function() {}
  formals(f) <- setNames(
    rep(list(quote(expr = )), length(arguments)),
    arguments
  )

  body(f) <- substitute(
    {
      call_info <- match.call()
      tool_args <- lapply(call_info[-1], eval)
      call_tool(tool_val, tool_args)
    },
    list(tool_val = tool)
  )

  f
}

mcp_tool_result_as_ellmer <- function(response) {
  if (is.null(response)) {
    return(NULL)
  }

  if (!is.null(response$error)) {
    mcp_abort_jsonrpc_error(response$error)
  }

  out <- mcp_tool_result_value(response$result)

  meta <- response$result[["_meta"]]
  # `_meta` must be a JSON object; ignore anything else rather than failing the call.
  if (!is.list(meta) || !is_named(meta)) {
    return(out)
  }
  # Servers on the 2026-07-28 release may identify themselves on every result.
  meta[[meta_server_info]] <- NULL
  if (length(meta) == 0) {
    return(out)
  }

  # `_meta` is for the client. `extra` keeps it out of what the model sees, and
  # merging at the top level lets servers set conventions like shinychat's
  # `extra$display`.
  if (!inherits(out, "ellmer::ContentToolResult")) {
    out <- ellmer::ContentToolResult(value = out)
  }
  # Fields mcptools sets itself, like `content`, take precedence.
  out@extra <- c(out@extra, meta[setdiff(names(meta), names(out@extra))])
  out
}

mcp_tool_result_value <- function(result) {
  if (is.null(result$content) && is.null(result$structuredContent)) {
    return(result)
  }

  content <- lapply(result$content %||% list(), mcp_content_as_ellmer)

  if (isTRUE(result$isError)) {
    return(ellmer::ContentToolResult(
      error = mcp_content_as_text(result$content)
    ))
  }

  if (!is.null(result$structuredContent)) {
    # ellmer doesn't serialize lists inside a `ContentToolResult`, and warns
    # when it serializes bare ones.
    structured <- to_json(result$structuredContent)
    if (length(content) == 0) {
      return(structured)
    }

    return(ellmer::ContentToolResult(
      value = structured,
      extra = list(content = content)
    ))
  }

  if (
    all(vapply(
      result$content,
      function(block) {
        identical(block$type, "text")
      },
      logical(1)
    ))
  ) {
    return(mcp_content_as_text(result$content))
  }

  if (length(content) == 1) {
    return(content[[1]])
  }

  content
}

mcp_abort_jsonrpc_error <- function(error, call = caller_env()) {
  code <- error$code %||% NA
  message <- error$message %||% "MCP JSON-RPC request failed."

  cli::cli_abort(
    c(
      "MCP JSON-RPC request failed.",
      i = "Code: {.val {code}}.",
      i = "Message: {message}."
    ),
    class = "mcptools_jsonrpc_error",
    jsonrpc_error = error,
    call = call
  )
}

mcp_content_as_ellmer <- function(content) {
  switch(
    content$type,
    text = ellmer::ContentText(text = content$text %||% ""),
    image = ellmer::ContentImageInline(
      type = content$mimeType %||% "image/png",
      data = content$data
    ),
    mcp_content_as_json_text(content)
  )
}

mcp_content_as_json_text <- function(content) {
  ellmer::ContentText(text = to_json(content))
}

mcp_content_as_text <- function(content) {
  if (is.null(content)) {
    return("")
  }

  text <- vapply(
    content,
    function(block) {
      if (identical(block$type, "text")) {
        return(block$text %||% "")
      }

      to_json(block)
    },
    character(1)
  )

  paste(text, collapse = "\n")
}

# client protocol: logging -----------------------------------------------------
log_cat_client <- function(x, append = TRUE) {
  log_file <- mcptools_client_log()
  cat(x, "\n\n", sep = "", append = append, file = log_file)
}

mcp_log_json_message <- function(prefix, message) {
  log_cat_client(c(prefix, to_json(mcp_redact_secrets(message))))
}

mcp_log_json_text <- function(prefix, text) {
  parsed <- tryCatch(
    jsonlite::parse_json(text),
    error = function(err) NULL
  )

  if (is.null(parsed)) {
    log_cat_client(c(prefix, text))
    return(invisible(NULL))
  }

  mcp_log_json_message(prefix, parsed)
}

mcp_redact_secrets <- function(x) {
  if (!is.list(x)) {
    return(x)
  }

  nms <- names(x)
  if (is.null(nms)) {
    return(lapply(x, mcp_redact_secrets))
  }

  secret_fields <- mcp_secret_fields()
  for (i in seq_along(x)) {
    name <- tolower(nms[[i]])
    if (nzchar(name) && name %in% secret_fields) {
      x[[i]] <- "<redacted>"
    } else {
      x[i] <- list(mcp_redact_secrets(x[[i]]))
    }
  }

  x
}

mcp_secret_fields <- function() {
  c(
    "authorization",
    "access_token",
    "refresh_token",
    "id_token",
    "client_secret",
    "secret",
    "password",
    "token"
  )
}

# client protocol: stdio --------------------------------------------------------
mcp_transport_stdio_send <- function(
  transport,
  message,
  expect_response = TRUE,
  timeout = transport$timeout,
  call = caller_env()
) {
  json_msg <- jsonlite::toJSON(message, auto_unbox = TRUE)
  mcp_log_json_message("FROM CLIENT: ", message)
  transport$process$write_input(paste0(json_msg, "\n"))

  if (!expect_response) {
    return(invisible(NULL))
  }

  process <- transport$process
  deadline <- Sys.time() + (timeout %||% Inf)

  # The reply arrives through the dispatcher, like replies to requests waiting
  # in the background; once this function returns, a late reply is dropped.
  reply <- new_environment()
  mcp_expect_reply(transport, message$id, function(response) {
    reply$response <- response
  })
  on.exit(mcp_unexpect_reply(transport, message$id), add = TRUE)

  while (Sys.time() < deadline) {
    process$poll_io(200)
    alive <- process$is_alive()
    lines <- process$read_output_lines()
    mcp_transport_stdio_dispatch(transport, lines, call = call)

    if (!is.null(reply$response)) {
      return(reply$response)
    }

    if (length(lines) == 0 && !(alive && process$is_incomplete_output())) {
      break
    }
  }

  log_cat_client("ALERT: No response received")
  return(NULL)
}

mcp_transport_stdio_close <- function(transport) {
  process <- transport$process
  if (is.null(process)) {
    return(invisible(FALSE))
  }

  if (isTRUE(process$is_alive())) {
    process$kill()
  }
  unlink(process$get_error_file())

  the$server_processes <- the$server_processes[
    !vapply(
      the$server_processes,
      identical,
      logical(1),
      process
    )
  ]

  invisible(TRUE)
}

# protocol messages ------------------------------------------------------------
# the handshake for servers that predate the 2026-07-28 release
# step 1: initialize the MCP connection
mcp_request_initialize <- function(id = 1L, capabilities = named_list()) {
  list(
    jsonrpc = "2.0",
    id = id,
    method = "initialize",
    params = list(
      protocolVersion = latest_legacy_protocol_version,
      capabilities = capabilities,
      clientInfo = mcp_client_info()
    )
  )
}

# step 2: send initialized notification
mcp_request_initialized <- function() {
  list(
    jsonrpc = "2.0",
    method = "notifications/initialized"
  )
}

mcp_request_cancelled <- function(request_id, reason = NULL) {
  params <- list(requestId = request_id)
  if (!is.null(reason)) {
    params$reason <- reason
  }

  list(
    jsonrpc = "2.0",
    method = "notifications/cancelled",
    params = params
  )
}
