# R/data.R
#
# Loads the three governed ADaM tables (ADSL, ADAE, ADTTE) from the SAFETY
# library on SAS Viya into R data frames at app start-up. commons registers
# them in an in-process, read-only DuckDB so the agent can write ad-hoc SQL
# against the SAME data the validated macros run on.
#
# This is the lower-trust path. The high-trust path (measures/safety.R) does
# not use these frames at all; it executes the macros on Viya directly.

library(viyar)

attest_lib_path <- function() Sys.getenv("ATTEST_SAS_LIB_PATH", unset = "/tmp/attest")

#' Open a compute session and assign the SAFETY libname. Shared with the
#' measures through the same option so the app uses one session per process.
attest_viya_session <- function(token = NULL) {
  url <- Sys.getenv("VIYA_URL", unset = "")
  if (nzchar(url)) viya_config(url = url)
  h <- if (is.null(token)) viya_session() else viya_session(token = token)
  viya_submit(h, sprintf('libname safety "%s" access=readonly;', attest_lib_path()))
  # Register as the default handle so the measures reuse this session
  handles <- getOption("attest.viya_handles", list())
  handles[["default"]] <- h
  options(attest.viya_handles = handles)
  h
}

#' Pull the governed tables from SAS. Returns a named list of data frames
#' plus a small metadata record for the sidebar.
load_safety_data <- function(h = attest_viya_session()) {
  t0 <- Sys.time()
  adsl  <- viya_read(h, "SAFETY", "ADSL", dates = c("TRTSDT", "TRTEDT"))
  adae  <- viya_read(h, "SAFETY", "ADAE", dates = c("ASTDT", "AENDT"))
  adtte <- viya_read(h, "SAFETY", "ADTTE")

  for (nm in c("adsl", "adae", "adtte")) {
    df <- get(nm)
    names(df) <- tolower(names(df))
    assign(nm, df)
  }

  list(
    adsl = adsl, adae = adae, adtte = adtte,
    meta = list(
      source     = "SAS Viya",
      library    = attest_lib_path(),
      loaded_at  = format(Sys.time(), "%Y-%m-%d %H:%M:%S %Z"),
      load_secs  = round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1),
      n_adsl     = nrow(adsl),
      n_adae     = nrow(adae),
      n_adtte    = nrow(adtte)
    )
  )
}

#' Cache the snapshot as RDS so restarts do not re-pull from Viya and so
#' the app can still start (SQL path only) if Viya is unreachable.
load_safety_data_cached <- function(cache = "app_cache/safety_snapshot.rds",
                                    refresh = Sys.getenv("ATTEST_REFRESH") == "1") {
  if (!refresh && file.exists(cache)) {
    d <- readRDS(cache)
    d$meta$source <- paste0(d$meta$source, " (cached snapshot)")
    return(d)
  }
  d <- tryCatch(load_safety_data(), error = function(e) {
    if (file.exists(cache)) {
      warning("Viya unreachable (", conditionMessage(e), "); using cached snapshot.")
      d <- readRDS(cache)
      d$meta$source <- "cached snapshot - Viya unreachable; trusted measures will fail"
      return(d)
    }
    stop("Cannot load safety data from Viya and no cache exists: ",
         conditionMessage(e))
  })
  dir.create(dirname(cache), showWarnings = FALSE, recursive = TRUE)
  saveRDS(d, cache)
  d
}
