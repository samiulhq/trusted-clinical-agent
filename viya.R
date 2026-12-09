# viya.R -- connection helpers for the AE reviewer app
#
# Auth resolution:
#   - On Posit Connect: exchange the viewer's session for a Viya OAuth token
#     via connectcreds (requires the Viya OAuth integration to be assigned to
#     this content item). Each viewer queries Viya *as themselves*.
#   - On Posit Workbench: viyar auto-detects the managed OAuth token, so
#     viya_session() needs nothing.
#   - Anywhere else: VIYA_TOKEN env var or a cached viya_login().

# Which Workbench managed-OAuth integration to use (regex, viyar-style).
WB_INTEGRATION <- Sys.getenv("VIYA_WB_INTEGRATION", "^sas-viya-caf$")

# Viya URL: leave unset on Workbench and viyar auto-detects it FROM the
# integration above -- token and URL then always belong to the same cluster.
# (A token from one integration sent to another cluster's URL is exactly
# what a 401 "Full authentication is required" looks like.) On Connect
# there is no integration to detect from, so VIYA_URL must be injected.
VIYA_URL <- Sys.getenv("VIYA_URL", "https://caf.pcluster.soleng.posit.it")

ADAM_PATH <- Sys.getenv("ADAM_PATH", "/home/cdisc-pilot/data/adam")

get_viya_session <- function() {
  viya_config(wb_integration = WB_INTEGRATION)
  if (nzchar(VIYA_URL)) viya_config(url = VIYA_URL)

  token <- NULL
  if (requireNamespace("connectcreds", quietly = TRUE) &&
      connectcreds::has_viewer_token()) {
    tok <- connectcreds::connect_viewer_token()
    token <- tok$access_token
    if (!nzchar(VIYA_URL))
      stop("On Connect, the VIYA_URL environment variable must be set ",
           "(inject_aws_env.R does this).")
  }

  # These clusters routinely 500 ("process initialization ... failed") on
  # the first session-creation attempts, especially when cold; be patient.
  if (is.null(token)) {
    viya_session(tries = 6, wait = 20)  # url/token resolve via viya_config()
  } else {
    viya_session(url = VIYA_URL, token = token, tries = 6, wait = 20)
  }
}

# Assign the read-only ADaM libref in the compute session. Stops with the
# log tail if the libname fails (bad mount, permissions, etc.).
assign_adam_lib <- function(h) {
  r <- viya_submit(h, sprintf(
    "libname adam \"%s\" access=readonly;", ADAM_PATH))
  errs <- grep("^ERROR", r$log, value = TRUE)
  if (!identical(r$state, "completed") || length(errs)) {
    stop("Failed to assign ADaM library: ",
         paste(utils::tail(c(errs, r$log), 5), collapse = "\n"))
  }
  invisible(h)
}
