# Legacy versions open with the `initialize` handshake. Modern versions (the
# 2026-07-28 release and later) have no handshake and instead carry the version
# in each request's `_meta`. Keep the lists apart so the handshake can never
# settle on a version that has no handshake.
legacy_protocol_versions <- c(
  "2024-11-05",
  "2025-03-26",
  "2025-06-18",
  "2025-11-25"
)

modern_protocol_versions <- c(
  "2026-07-28"
)

supported_protocol_versions <- c(
  legacy_protocol_versions,
  modern_protocol_versions
)

latest_legacy_protocol_version <- legacy_protocol_versions[
  length(legacy_protocol_versions)
]

latest_modern_protocol_version <- modern_protocol_versions[
  length(modern_protocol_versions)
]

default_http_protocol_version <- "2025-03-26"

meta_protocol_version <- "io.modelcontextprotocol/protocolVersion"
meta_client_capabilities <- "io.modelcontextprotocol/clientCapabilities"
meta_client_info <- "io.modelcontextprotocol/clientInfo"
meta_server_info <- "io.modelcontextprotocol/serverInfo"
meta_subscription_id <- "io.modelcontextprotocol/subscriptionId"

negotiate_protocol_version <- function(client_version) {
  if (client_version %in% legacy_protocol_versions) {
    client_version
  } else {
    latest_legacy_protocol_version
  }
}

is_supported_protocol_version <- function(version) {
  is_string(version) && version %in% supported_protocol_versions
}

is_modern_protocol_version <- function(version) {
  is_string(version) && version %in% modern_protocol_versions
}

protocol_version_gte <- function(version, reference) {
  version >= reference
}

protocol_version_lt <- function(version, reference) {
  version < reference
}
