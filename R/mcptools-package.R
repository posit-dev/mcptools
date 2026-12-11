# nocov start
#' @keywords internal
"_PACKAGE"

## usethis namespace: start
#' @import rlang
#' @importFrom R6 R6Class
#' @importFrom stats setNames
## usethis namespace: end
NULL

.onLoad <- function(libname, pkgname) {
  the$socket_url <- socket_url()
}

.onUnload <- function(libpath) {
  cleanup_session_socket()
}
# nocov end
