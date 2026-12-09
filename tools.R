# tools.R -- ellmer tools that run live SAS in Viya via viyar
#
# make_tools(h_fn, record) returns a list of ellmer tools bound to one
# compute session. After every SAS run the tool calls
#   record(code, log, df, ods = NULL, tool, status, secs)
# so the app can append the run to its evidence history (SAS code, log,
# result table, ODS HTML documents, plus status/duration metadata).

RESULT_TABLE <- "WORK.AE_RESULT"
MAX_ROWS_TO_MODEL <- 40

# ---- helpers ----------------------------------------------------------------

df_to_md <- function(df, max_rows = MAX_ROWS_TO_MODEL) {
  if (is.null(df) || !nrow(df)) return("(no rows returned)")
  shown <- utils::head(df, max_rows)
  hdr <- paste0("| ", paste(names(shown), collapse = " | "), " |")
  sep <- paste0("|", paste(rep("---", ncol(shown)), collapse = "|"), "|")
  rows <- apply(shown, 1, function(r)
    paste0("| ", paste(trimws(as.character(r)), collapse = " | "), " |"))
  extra <- if (nrow(df) > max_rows)
    sprintf("\n(showing %d of %d rows)", max_rows, nrow(df)) else ""
  paste0(paste(c(hdr, sep, rows), collapse = "\n"), extra,
         sprintf("\n\nTotal rows: %d", nrow(df)))
}

elapsed_s <- function(t0) round(as.numeric(difftime(Sys.time(), t0,
                                                    units = "secs")), 1)

# Light guardrails: single read-only SELECT against the ADaM library.
validate_select <- function(query) {
  q <- tolower(gsub("\\s+", " ", trimws(query)))
  q <- sub(";\\s*$", "", q)
  if (!startsWith(q, "select "))
    return("Rejected: query must be a single SELECT statement.")
  if (grepl(";", q, fixed = TRUE))
    return("Rejected: multiple statements are not allowed.")
  banned <- "\\b(insert|update|delete|drop|alter|create|execute|call|connect)\\b"
  if (grepl(banned, q))
    return("Rejected: only read-only SELECT queries are allowed.")
  if (!grepl("\\badam\\.(adae|adsl)\\b", q))
    return("Rejected: query only adam.adae and/or adam.adsl.")
  refs <- regmatches(q, gregexpr("\\b[a-z_][a-z0-9_]*\\.[a-z0-9_]+\\b", q))[[1]]
  bad <- setdiff(grep("^adam\\.", refs, value = TRUE),
                 c("adam.adae", "adam.adsl"))
  if (length(bad))
    return(paste0("Rejected: table(s) not allowed: ",
                  paste(unique(bad), collapse = ", ")))
  NULL
}

# Run one SELECT in Viya, read back the result, record evidence, and return
# a string for the model (markdown table on success, log tail on failure so
# the model can correct itself and retry).
#
# IMPORTANT: success is judged from THIS job's log, not from r$state. SAS's
# error state is sticky within a compute session -- after any failed
# submission, every subsequent job in the session reports state "error"
# even with a clean log. Since the agent is *expected* to occasionally
# submit a bad query and self-correct, trusting `state` would make every
# query after the first mistake look like a failure.
run_select_in_viya <- function(h, select_stmt, record, tool_name = "run_sql") {
  if (is.null(h))
    return("Not connected to SAS Viya. Ask the user to press 'Retry connection'.")
  t0 <- Sys.time()
  select_stmt <- sub(";\\s*$", "", trimws(select_stmt))
  code <- sprintf(
    "proc sql noprint;\ncreate table %s as\n%s;\nquit;",
    RESULT_TABLE, select_stmt)
  r <- tryCatch(viya_submit(h, code, timeout_s = 90),
                error = function(e) e)
  if (inherits(r, "error")) {
    record(code, conditionMessage(r), NULL,
           tool = tool_name, status = "error", secs = elapsed_s(t0))
    return(paste("Request to Viya failed:", conditionMessage(r)))
  }
  errs <- grep("^ERROR", r$log, value = TRUE)
  if (r$state %in% c("failed", "canceled") || length(errs)) {
    record(code, paste(r$log, collapse = "\n"), NULL,
           tool = tool_name, status = "error", secs = elapsed_s(t0))
    return(paste0(
      "SAS PROC SQL did not complete cleanly (state: ", r$state, ").\n",
      "Relevant log lines:\n",
      paste(utils::head(grep("^(ERROR|NOTE: Line|WARNING)", r$log,
                             value = TRUE), 10), collapse = "\n"),
      "\nFix the query and try again (check column names/values; ",
      "SAS string comparisons are case-sensitive)."))
  }
  df <- tryCatch(viya_read(h, "WORK", "AE_RESULT", max_rows = 5000),
                 error = function(e) e)
  if (inherits(df, "error")) {
    record(code, paste(r$log, collapse = "\n"), NULL,
           tool = tool_name, status = "error", secs = elapsed_s(t0))
    return(paste("Query ran but reading the result failed:",
                 conditionMessage(df)))
  }
  record(code, paste(r$log, collapse = "\n"), df,
         tool = tool_name, status = "completed", secs = elapsed_s(t0))
  df_to_md(df)
}

# ---- tool factory -----------------------------------------------------------

# h_fn: zero-arg function returning the current viyar handle (or NULL).
# A getter rather than the handle itself, so tools registered at app start
# pick up a connection established later via the Retry button.
make_tools <- function(h_fn, record) {
  ae_overview <- function() {
    run_select_in_viya(h_fn(), "
select a.TRT01A as arm,
       count(distinct a.USUBJID) as n_safety,
       count(distinct case when e.USUBJID is not null
                           then e.USUBJID end) as n_any_teae,
       count(distinct case when e.AESER = 'Y'
                           then e.USUBJID end) as n_serious,
       count(distinct case when e.AESEV = 'SEVERE'
                           then e.USUBJID end) as n_severe,
       count(distinct case when e.AEREL in ('POSSIBLE','PROBABLE')
                           then e.USUBJID end) as n_drug_related
  from adam.adsl a
  left join adam.adae e
    on a.USUBJID = e.USUBJID and e.TRTEMFL = 'Y'
 where a.SAFFL = 'Y'
 group by a.TRT01A", record, tool_name = "ae_overview")
  }

  run_sql <- function(query) {
    problem <- validate_select(query)
    if (!is.null(problem)) return(problem)
    run_select_in_viya(h_fn(), query, record, tool_name = "run_sql")
  }

  # Arbitrary SAS submission. The tool owns the ODS lifecycle: destinations
  # persist across jobs in a compute session while results are fetched per
  # job -- one unbalanced open/close and every subsequent job returns an
  # empty HTML shell. Force-closing and reopening around EVERY submission
  # keeps each job self-contained. (The leading close emits only a WARNING
  # when nothing is open.)
  run_sas <- function(code, result_table = "") {
    h <- h_fn()
    if (is.null(h))
      return("Not connected to SAS Viya. Ask the user to press 'Retry connection'.")
    t0 <- Sys.time()
    wrapped <- paste(
      "ods html5(id=viyar) close;",
      "ods html5(id=viyar);",
      "ods graphics on / outputfmt=svg;",
      code,
      "ods html5(id=viyar) close;",
      sep = "\n")
    # Tool calls are synchronous: the whole app blocks while SAS runs, so
    # cap the wait at something a person will sit through.
    r <- tryCatch(
      viya_submit(h, wrapped, timeout_s = 90,
                  output = c("log", "listing", "html")),
      error = function(e) e)
    if (inherits(r, "error")) {
      record(wrapped, conditionMessage(r), NULL,
             tool = "run_sas", status = "error", secs = elapsed_s(t0))
      return(paste("Request to Viya failed:", conditionMessage(r)))
    }
    log_txt <- paste(r$log, collapse = "\n")
    errs <- grep("^ERROR", r$log, value = TRUE)
    hard_fail <- r$state %in% c("failed", "canceled")
    status <- if (hard_fail || length(errs)) "error"
      else if (!r$state %in% c("completed", "warning")) "timeout"
      else "completed"

    df <- NULL
    tbl_md <- ""
    if (nzchar(result_table) && identical(status, "completed")) {
      tbl <- toupper(sub("^work\\.", "", tolower(trimws(result_table))))
      df <- tryCatch(viya_read(h, "WORK", tbl, max_rows = 5000),
                     error = function(e) e)
      if (inherits(df, "error")) {
        tbl_md <- paste0("\n\nCould not read WORK.", tbl, ": ",
                         conditionMessage(df))
        df <- NULL
      } else {
        tbl_md <- paste0("\n\nWORK.", tbl, ":\n", df_to_md(df))
      }
    }

    # The results collection includes graph image files (SGPlot.png, ...)
    # as separate ODS items when the PNG device is used; fetched as text
    # they are mangled binary. Keep only actual HTML documents with real
    # content (a table or graph) so the panel never renders a blank frame.
    ods <- if (length(r$html)) r$html else NULL
    if (!is.null(ods)) {
      is_html <- grepl("\\.html?$", names(ods), ignore.case = TRUE) |
        grepl("^\\s*(<!DOCTYPE|<html|<\\?xml)", substr(ods, 1, 200),
              ignore.case = TRUE)
      has_content <- grepl("<table|<svg|<img", ods, ignore.case = TRUE)
      ods <- ods[is_html & has_content]
      if (!length(ods)) ods <- NULL
    }
    record(wrapped, log_txt, df, ods,
           tool = "run_sas", status = status, secs = elapsed_s(t0))

    if (identical(status, "error")) {
      return(paste0(
        "SAS job did not complete cleanly (state: ", r$state, ").\n",
        "ERROR lines:\n",
        paste(utils::head(errs, 10), collapse = "\n"),
        "\nFix the code and try again."))
    }
    if (identical(status, "timeout")) {
      return(paste0(
        "The SAS job was still '", r$state, "' when the 90s polling window",
        " ended -- it is too slow for this interactive app and may still be",
        " occupying the compute session. Tell the user, and if they want",
        " this analysis, propose a much cheaper formulation (subset the",
        " data, simplify the model, or precompute summaries with PROC SQL",
        " first). Do NOT immediately resubmit the same code."))
    }
    ods_md <- if (!is.null(ods)) {
      sprintf(paste0("\n\nODS HTML output (%d document%s: %s) is now",
                     " displayed to the user in the evidence panel --",
                     " refer to it, do not re-describe every value."),
              length(ods), if (length(ods) > 1) "s" else "",
              paste(names(ods), collapse = ", "))
    } else ""
    listing <- r$listing
    listing_md <- if (length(listing) && any(nzchar(listing))) {
      paste0("Listing output:\n```\n",
             paste(utils::head(listing, 200), collapse = "\n"),
             "\n```")
    } else if (is.null(ods)) {
      paste("Job completed with no displayed output (normal for DATA",
            "steps and PROC SQL noprint; pass result_table to read back",
            "a WORK dataset you created).")
    } else ""
    paste0("SAS job completed.\n", listing_md, ods_md, tbl_md)
  }

  list(
    ellmer::tool(
      ae_overview,
      name = "ae_overview",
      description = paste(
        "Standard treatment-emergent adverse event overview: subjects with",
        "any TEAE, serious, severe, and drug-related AEs by treatment arm,",
        "with safety-population denominators. Runs PROC SQL in SAS Viya.",
        "Use this first for any general question about the AE profile.")
    ),
    ellmer::tool(
      run_sas,
      name = "run_sas",
      description = paste(
        "Submit arbitrary SAS code to the governed Viya compute session:",
        "DATA steps, PROC FREQ/MEANS/UNIVARIATE/LIFETEST, SGPLOT graphs,",
        "etc. The ADaM library is assigned as ADAM (read-only); create",
        "outputs in WORK. Do NOT include any ODS statements -- the tool",
        "wraps your code in a managed `ods html5` destination (SVG",
        "graphics) automatically, and all procedure output and graphs are",
        "rendered to the user as HTML. Returns any ERROR lines from the",
        "log on failure. Use run_sql for simple queries; use this when",
        "you need a real procedure or a graph."),
      arguments = list(
        code = ellmer::type_string(
          "Complete SAS code to submit, newlines allowed."),
        result_table = ellmer::type_string(paste(
          "Optional: name of a WORK dataset this code creates, to read",
          "back and include as a table (e.g. 'AE_SUMMARY'). Empty string",
          "for none."), required = FALSE))
    ),
    ellmer::tool(
      run_sql,
      name = "run_sql",
      description = paste(
        "Run a single read-only PROC SQL SELECT statement against the CDISC",
        "ADaM data in SAS Viya (tables: adam.adae, adam.adsl). The SELECT is",
        "wrapped in CREATE TABLE ... AS and executed in a governed compute",
        "session under the current user's identity. Returns the result as a",
        "markdown table, or SAS log errors to correct. Do not end the query",
        "with a semicolon. Prefer count(distinct USUBJID) for subject counts."),
      arguments = list(
        query = ellmer::type_string(paste(
          "A single SAS PROC SQL SELECT statement using only adam.adae",
          "and/or adam.adsl. Example: select TRTA, count(distinct USUBJID)",
          "as n from adam.adae where TRTEMFL='Y' and AESER='Y' group by",
          "TRTA")))
    )
  )
}
