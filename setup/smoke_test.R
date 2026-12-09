# setup/smoke_test.R -- exercise every trusted measure without an LLM or Shiny
#
#   Rscript setup/smoke_test.R        (from the project root)
#
# Connects to Viya exactly as the app does (viya.R), assigns ADAM, then calls
# each measure the way commons would (model-supplied arguments only). The
# evidence recorder is replaced by a printer. Failures print the first SAS
# ERROR lines.

library(viyar)
source("viya.R")
source("measures/safety.R")

h <- get_viya_session()
assign_adam_lib(h)
cat(sprintf("Connected: %s (session %s)\n", h$base, substr(h$session, 1, 8)))

options(
  sra.viya_h = h,
  sra.record = function(code, log, df, ods = NULL, tool = "sas",
                        status = "completed", secs = NA) {
    cat(sprintf("   [record] %-14s %-9s %5ss  rows=%s  ods=%d\n", tool, status,
                secs, if (is.null(df)) "-" else nrow(df), length(ods)))
  }
)

run <- function(label, expr) {
  cat(sprintf("\n== %s\n", label))
  out <- tryCatch(expr, error = function(e) { cat("FAILED:", conditionMessage(e), "\n"); NULL })
  if (!is.null(out)) {
    cat("ok ->", class(out)[1], "\n")
    if (inherits(out, "gt_tbl")) print(utils::head(out[["_data"]], 8))
  }
  invisible(out)
}

run("ae_overview()",                       ae_overview())
run("ae_incidence_by_term(AEBODSYS)",      ae_incidence_by_term("AEBODSYS"))
run("ae_incidence_by_term(AEDECOD, 10)",   ae_incidence_by_term("AEDECOD", FALSE, 10L))
run("ae_incidence_by_term(serious PT)",    ae_incidence_by_term("AEDECOD", TRUE, 0L))
run("demographics_by_arm()",               demographics_by_arm())
run("km_median_by_arm()",                  km_median_by_arm())
p <- run("km_plot()",                      km_plot())
if (!is.null(p)) {
  dir.create("app_cache", showWarnings = FALSE)
  ggplot2::ggsave("app_cache/km_smoke.png", p, width = 7, height = 4.5)
  cat("plot -> app_cache/km_smoke.png\n")
}
run("sae_listing(High Dose)",              sae_listing("Xanomeline High Dose"))

viya_end(h)
cat("\nDone. If everything printed ok, the trusted pool is live.\n")
