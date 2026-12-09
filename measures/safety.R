# measures/safety.R -- the trusted calculation pool
#
# Every @measure is a thin R wrapper around ONE validated SAS macro in
# sas/macros/. The macro runs in the viewer's SAS Viya compute session
# (viyar) against the read-only ADAM library, exactly the way run_sas in
# tools.R submits code: wrapped in a managed `ods html5` destination, status
# judged from this job's log (SAS's error state is sticky per session), ODS
# documents filtered to real content. Each run is pushed to the evidence
# panel through the session's record() callback, so a green-shield answer
# and its SAS code / log / result / ODS output sit side by side.
#
# commons runs measures in the main app process, inside the Shiny session
# that owns the chat, so shiny::getDefaultReactiveDomain() gives us the
# viewer's compute session handle and the evidence recorder (both stashed
# in session$userData by app.R). Agent-written R runs elsewhere, in a
# sandbox with no network: it cannot reach Viya. The only path from the
# model to SAS is a macro listed here.

# ---- session context ---------------------------------------------------------

#' Current session's Viya handle + evidence recorder. Falls back to
#' options() so setup/smoke_test.R can drive the measures without Shiny.
sra_ctx <- function() {
  s <- shiny::getDefaultReactiveDomain()
  if (!is.null(s) && !is.null(s$userData$viya_h)) {
    return(list(h = s$userData$viya_h(), record = s$userData$record))
  }
  list(h = getOption("sra.viya_h"), record = getOption("sra.record"))
}

# ---- SAS helpers ---------------------------------------------------------------

sas_macro_source <- function(name) {
  path <- file.path("sas", "macros", paste0(name, ".sas"))
  if (!file.exists(path)) stop("SAS macro source not found: ", path)
  paste(readLines(path, warn = FALSE), collapse = "\n")
}

sas_macro_version <- function(name) {
  src <- sas_macro_source(name)
  m <- regmatches(src, regexpr("Version\\s*:\\s*[0-9.]+", src))
  if (length(m) == 0) "unversioned" else sub("Version\\s*:\\s*", "", m)
}

.elapsed <- function(t0) round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1)

#' Submit macro definition + call; return the run record. Stops (so commons
#' surfaces the failure to the model) when the log has ERROR lines or the
#' job failed; a timeout is also an error for a trusted calculation.
run_sas_macro <- function(name, call, result_table) {
  ctx <- sra_ctx()
  h <- ctx$h
  if (is.null(h)) {
    stop("Not connected to SAS Viya; the validated calculation cannot run. ",
         "Ask the user to press 'Retry connection'.")
  }
  rec <- ctx$record %||% function(...) invisible(NULL)
  t0 <- Sys.time()

  wrapped <- paste(
    "ods html5(id=viyar) close;",
    "ods html5(id=viyar);",
    "ods graphics on / outputfmt=svg;",
    sprintf("/* ---- trusted macro %%%s v%s ---- */", name, sas_macro_version(name)),
    sas_macro_source(name),
    call,
    "ods html5(id=viyar) close;",
    sep = "\n"
  )

  r <- tryCatch(
    viyar::viya_submit(h, wrapped, timeout_s = 90, output = c("log", "html")),
    error = function(e) e
  )
  if (inherits(r, "error")) {
    rec(wrapped, conditionMessage(r), NULL, tool = paste0("%", name),
        status = "error", secs = .elapsed(t0))
    stop("Request to Viya failed: ", conditionMessage(r))
  }

  log_txt <- paste(r$log, collapse = "\n")
  errs <- grep("^ERROR", r$log, value = TRUE)
  status <- if (r$state %in% c("failed", "canceled") || length(errs)) "error"
    else if (!r$state %in% c("completed", "warning")) "timeout"
    else "completed"

  ods <- if (length(r$html)) r$html else NULL
  if (!is.null(ods)) {
    is_html <- grepl("\\.html?$", names(ods), ignore.case = TRUE) |
      grepl("^\\s*(<!DOCTYPE|<html|<\\?xml)", substr(ods, 1, 200), ignore.case = TRUE)
    has_content <- grepl("<table|<svg|<img", ods, ignore.case = TRUE)
    ods <- ods[is_html & has_content]
    if (!length(ods)) ods <- NULL
  }

  df <- NULL
  if (identical(status, "completed")) {
    df <- tryCatch(
      viyar::viya_read(h, "WORK", toupper(result_table), max_rows = 5000),
      error = function(e) e
    )
    if (inherits(df, "error")) {
      status <- "error"
      log_txt <- paste0(log_txt, "\n\nR: could not read WORK.", toupper(result_table),
                        ": ", conditionMessage(df))
      df <- NULL
    } else {
      names(df) <- tolower(names(df))
    }
  }

  rec(wrapped, log_txt, df, ods, tool = paste0("%", name),
      status = status, secs = .elapsed(t0))

  if (identical(status, "error")) {
    stop("SAS macro %", name, " did not complete cleanly (state: ", r$state, ").\n",
         paste(utils::head(errs, 5), collapse = "\n"))
  }
  if (identical(status, "timeout")) {
    stop("SAS macro %", name, " was still '", r$state,
         "' after 90s; the validated calculation could not be completed.")
  }
  invisible(list(df = df, log = r$log, ods = ods, h = h))
}

#' Read another WORK dataset produced by the same macro run
read_work <- function(table) {
  h <- sra_ctx()$h
  df <- viyar::viya_read(h, "WORK", toupper(table), max_rows = 5000)
  names(df) <- tolower(names(df))
  df
}

sas_source_note <- function(macro, proc) {
  sprintf(
    "Computed in SAS Viya by validated macro %%%s v%s (%s) on library ADAM, %s. SAS code, log and ODS output are in the evidence panel.",
    macro, sas_macro_version(macro), proc, format(Sys.time(), "%Y-%m-%d %H:%M %Z")
  )
}

pivot_n_pct <- function(df, row_var, row_label) {
  df$cell <- sprintf("%d (%.1f%%)", as.integer(df$n), df$pct)
  wide <- stats::reshape(
    df[, c(row_var, "trt01a", "cell")],
    idvar = row_var, timevar = "trt01a", direction = "wide"
  )
  names(wide) <- sub("^cell\\.", "", names(wide))
  names(wide)[names(wide) == row_var] <- row_label
  rownames(wide) <- NULL
  wide
}

pop_label <- function(pop) {
  switch(toupper(pop),
    SAFFL = "Safety population", ITTFL = "ITT population",
    EFFFL = "Efficacy population", toupper(pop))
}

`%||%` <- function(a, b) if (is.null(a)) b else a

# ---- measures ---------------------------------------------------------------

#' Adverse event overview by treatment arm
#'
#' The standard TEAE overview table: subjects with any TEAE, serious TEAE,
#' severe TEAE, drug-related TEAE (POSSIBLE/PROBABLE) and TEAE with fatal
#' outcome, counted at the subject level with percentages over the
#' population denominator from ADSL. Runs validated SAS macro %ae_overview
#' on SAS Viya against ADAM.ADAE / ADAM.ADSL. Use first for any general
#' question about the AE profile.
#'
#' @param population `enum[SAFFL, ITTFL, EFFFL]` ADSL population flag for
#'   denominator and subject selection. Default SAFFL.
#' @return A table, one row per category and one column per actual
#'   treatment arm, cells formatted n (%).
#' @measure
ae_overview <- function(population = "SAFFL") {
  run <- run_sas_macro("ae_overview",
                       sprintf("%%ae_overview(pop=%s);", population),
                       result_table = "AE_OVERVIEW")
  wide <- pivot_n_pct(run$df, "category", "Category")
  gt::gt(wide) |>
    gt::tab_header(title = "Overview of treatment-emergent adverse events",
                   subtitle = pop_label(population)) |>
    gt::tab_source_note(sas_source_note("ae_overview", "PROC SQL / PROC SUMMARY"))
}

#' TEAE incidence by system organ class or preferred term
#'
#' Subject-level incidence of treatment-emergent adverse events by MedDRA
#' system organ class (AEBODSYS) or preferred term (AEDECOD), by actual
#' treatment arm, with percentages over the population denominator.
#' Optionally serious events only and/or the N most frequent terms.
#' Runs validated SAS macro %ae_by_term on SAS Viya.
#'
#' @param level `enum[AEBODSYS, AEDECOD]` MedDRA level. Default AEBODSYS.
#' @param serious_only `boolean` Restrict to serious TEAEs (AESER = Y).
#'   Default FALSE.
#' @param top_n `integer` Keep only the N most frequent terms overall
#'   (0 = all). Default 0.
#' @param population `enum[SAFFL, ITTFL, EFFFL]` ADSL population flag.
#'   Default SAFFL.
#' @return A table, one row per term, one column per arm, n (%).
#' @measure
ae_incidence_by_term <- function(level = "AEBODSYS", serious_only = FALSE,
                                 top_n = 0L, population = "SAFFL") {
  call <- sprintf("%%ae_by_term(pop=%s, level=%s, serious=%s, top=%d);",
                  population, level, if (isTRUE(serious_only)) "Y" else "N",
                  as.integer(top_n))
  run <- run_sas_macro("ae_by_term", call, result_table = "AE_BY_TERM")
  df <- run$df[order(run$df$rank, run$df$trt01a), ]
  label <- if (toupper(level) == "AEBODSYS") "System organ class" else "Preferred term"
  wide <- pivot_n_pct(df, "term", label)
  gt::gt(wide) |>
    gt::tab_header(
      title = sprintf("%sTEAE incidence by %s",
                      if (isTRUE(serious_only)) "Serious " else "", tolower(label)),
      subtitle = sprintf("%s%s", pop_label(population),
                         if (top_n > 0) sprintf(" - top %d terms", as.integer(top_n)) else "")
    ) |>
    gt::tab_source_note(sas_source_note("ae_by_term", "PROC SQL"))
}

#' Demographics and baseline characteristics by arm
#'
#' Age (n, mean, SD, median, min, max) and sex, race and age-group counts
#' with percentages, by actual treatment arm. Runs validated SAS macro
#' %demog on SAS Viya against ADAM.ADSL.
#'
#' @param population `enum[SAFFL, ITTFL, EFFFL]` ADSL population flag.
#'   Default SAFFL.
#' @return A table with one column per arm.
#' @measure
demographics_by_arm <- function(population = "SAFFL") {
  run <- run_sas_macro("demog", sprintf("%%demog(pop=%s);", population),
                       result_table = "DEMOG_NUM")
  num <- run$df
  cat <- read_work("DEMOG_CAT")

  num_rows <- do.call(rbind, lapply(split(num, num$trt01a), function(d) {
    data.frame(
      Characteristic = c("Age (years): n", "Age (years): mean (SD)",
                         "Age (years): median", "Age (years): min, max"),
      trt01a = d$trt01a[1],
      cell = c(sprintf("%d", as.integer(d$n)),
               sprintf("%.1f (%.2f)", d$mean, d$sd),
               sprintf("%.1f", d$median),
               sprintf("%g, %g", d$min, d$max)),
      stringsAsFactors = FALSE)
  }))
  cat$Characteristic <- sprintf("%s: %s", cat$variable, cat$category)
  cat$cell <- sprintf("%d (%.1f%%)", as.integer(cat$n), cat$pct)
  long <- rbind(num_rows, cat[, c("Characteristic", "trt01a", "cell")])
  wide <- stats::reshape(long, idvar = "Characteristic", timevar = "trt01a",
                         direction = "wide")
  names(wide) <- sub("^cell\\.", "", names(wide))
  rownames(wide) <- NULL

  gt::gt(wide) |>
    gt::tab_header(title = "Demographics and baseline characteristics",
                   subtitle = pop_label(population)) |>
    gt::tab_source_note(sas_source_note("demog", "PROC SUMMARY / PROC SQL"))
}

#' Kaplan-Meier summary of time to first treatment-emergent AE
#'
#' Median time (days from first dose) to first TEAE with 95% confidence
#' limits per arm, plus log-rank and Wilcoxon homogeneity tests. Time to
#' event is derived inside the macro from ADAM.ADAE and ADAM.ADSL (subjects
#' without a TEAE censored at treatment duration). PROC LIFETEST
#' product-limit method, validated SAS macro %km on SAS Viya. The KM plot
#' itself appears in the evidence panel (ODS output).
#'
#' @param population `enum[SAFFL, ITTFL, EFFFL]` ADSL population flag.
#'   Default SAFFL.
#' @return A table of median (95% CI) per arm and homogeneity test p-values.
#' @measure
km_median_by_arm <- function(population = "SAFFL") {
  run <- run_sas_macro("km", sprintf("%%km(pop=%s);", population),
                       result_table = "KM_QUARTILES")
  q <- run$df
  h <- read_work("KM_HOMTESTS")

  med <- q[q$percent == 50, ]
  fmt <- function(x) ifelse(is.na(x), "NE", format(round(x, 1), nsmall = 1))
  med$`Median (95% CI), days` <- sprintf("%s (%s, %s)", fmt(med$estimate),
                                         fmt(med$lowerlimit), fmt(med$upperlimit))
  tbl <- med[, c("trt01a", "Median (95% CI), days")]
  names(tbl)[1] <- "Treatment arm"
  rownames(tbl) <- NULL
  tests <- sprintf("%s p = %s", h$test, format.pval(h$probchisq, digits = 3))

  gt::gt(tbl) |>
    gt::tab_header(title = "Time to first TEAE - Kaplan-Meier medians",
                   subtitle = sprintf("%s; %s", pop_label(population),
                                      paste(tests, collapse = "; "))) |>
    gt::tab_footnote("NE = not estimable (median not reached).") |>
    gt::tab_source_note(sas_source_note("km", "PROC LIFETEST, method=KM"))
}

#' Kaplan-Meier plot of time to first treatment-emergent AE
#'
#' Step curves per arm drawn from the PROC LIFETEST SurvivalPlot ODS table
#' produced by validated SAS macro %km on SAS Viya. Use km_median_by_arm
#' for the numbers.
#'
#' @param population `enum[SAFFL, ITTFL, EFFFL]` ADSL population flag.
#'   Default SAFFL.
#' @return A ggplot of event-free probability versus study day.
#' @measure
km_plot <- function(population = "SAFFL") {
  run <- run_sas_macro("km", sprintf("%%km(pop=%s);", population),
                       result_table = "KM_SURVPLOT")
  s <- run$df[!is.na(run$df$survival), ]
  s <- s[order(s$trt01a, s$time), ]
  cens <- s[!is.na(s$censored), ]

  ggplot2::ggplot(s, ggplot2::aes(x = time, y = survival, colour = trt01a)) +
    ggplot2::geom_step(linewidth = 0.8) +
    ggplot2::geom_point(data = cens, shape = 3, size = 1.8, show.legend = FALSE) +
    ggplot2::scale_y_continuous(limits = c(0, 1), labels = scales::percent) +
    ggplot2::labs(title = "Time to first treatment-emergent adverse event",
                  subtitle = sprintf("Kaplan-Meier estimate, %s", pop_label(population)),
                  x = "Study day", y = "Event-free probability",
                  colour = "Treatment arm",
                  caption = sas_source_note("km", "PROC LIFETEST SurvivalPlot")) +
    ggplot2::theme_minimal(base_size = 12) +
    ggplot2::theme(legend.position = "bottom")
}

#' Listing of serious treatment-emergent adverse events
#'
#' One row per serious TEAE record: arm, subject, age, sex, SOC, preferred
#' term, onset/end study day, severity, relationship, outcome. Runs
#' validated SAS macro %sae_listing on SAS Viya.
#'
#' @param arm `string` Optional actual treatment arm (TRTA value, e.g.
#'   "Xanomeline High Dose") to restrict to. Empty string for all arms.
#' @param population `enum[SAFFL, ITTFL, EFFFL]` ADSL population flag.
#'   Default SAFFL.
#' @return A listing table.
#' @measure
sae_listing <- function(arm = "", population = "SAFFL") {
  arm <- gsub('"', "", arm)
  run <- run_sas_macro("sae_listing",
                       sprintf("%%sae_listing(pop=%s, arm=%s);", population, arm),
                       result_table = "SAE_LISTING")
  df <- run$df
  names(df) <- c("Arm", "Subject", "Age", "Sex", "SOC", "Preferred term",
                 "Onset day", "End day", "Severity", "Relationship",
                 "Outcome")[seq_along(names(df))]
  gt::gt(df) |>
    gt::tab_header(title = "Serious treatment-emergent adverse events",
                   subtitle = sprintf("%s%s", pop_label(population),
                                      if (nzchar(arm)) paste0(" - ", arm) else "")) |>
    gt::tab_source_note(sas_source_note("sae_listing", "PROC SQL"))
}
