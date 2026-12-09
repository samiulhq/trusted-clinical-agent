# Safety Review Assistant (commons edition) -- CDISC pilot data, SAS Viya + Posit
#
# Merge of two sol-eng demos:
#   * safety-review-assistant: an ellmer agent that runs live SAS in Viya via
#     viyar and surfaces every run's code / log / result / ODS output in an
#     evidence panel. Auth per viewer (connectcreds on Connect, managed OAuth
#     on Workbench). Data already in Viya as the ADAM library.
#   * TrialLens: a commons agent (Claude on AWS Bedrock) whose answers are
#     deterministically labelled Trusted / Cited / Untrusted by the path the
#     agent took, with trusted calculations in measures/*.R.
#
# Here the trusted calculations ARE validated SAS macros (sas/macros/),
# executed on Viya by the measures; commons' own ad-hoc SQL runs against a
# per-session DuckDB snapshot of ADAM.ADSL / ADAM.ADAE pulled with
# viya_read() under the viewer's identity. Every macro run lands in the
# evidence panel, so the green shield and the SAS log sit side by side.

# viyar's runtime deps, loaded unconditionally so rsconnect puts them in the
# Connect manifest. Loaded FIRST so that shiny masks jsonlite::validate(),
# not the other way round.
library(httr2); library(curl); library(jsonlite); library(openssl)
library(paws.common)  # ellmer's Bedrock auth backend (Suggests, so explicit)
library(shiny)
library(bslib)
library(shinychat)
library(ellmer)
library(commons)
library(DT)
library(promises)
library(duckdb)
library(gt)
library(ggplot2)
library(viyar)        # install: pak::pak("sol-eng/viyar")
library(connectcreds)
source("viya.R")      # get_viya_session(), assign_adam_lib()
source("tools.R")     # make_tools(): optional raw run_sas/run_sql (see below)
source("agent.R")     # make_connection(), close_connection(), make_agent()

`%||%` <- function(a, b) if (is.null(a)) b else a

MAX_RUNS <- 20

# Opt in to ALSO give the agent the safety-review raw tools (run_sas,
# run_sql, ae_overview) on top of the commons pool. Every answer then gets
# SAS evidence, but answers produced through these tools carry no commons
# provenance mark, because commons doesn't know them. Off by default: the
# point of this build is the mark.
EXTRA_SAS_TOOLS <- Sys.getenv("SRA_EXTRA_SAS_TOOLS") == "1"

# Clickable examples: shinychat turns class="suggestion" spans into chips;
# adding "submit" makes a click send the question immediately.
suggest <- function(txt) sprintf('<span class="suggestion submit">%s</span>', txt)
WELCOME <- paste(
  "**Safety Review Assistant** -- Ask about adverse events in study CDISCPILOT01.",
  "Trusted answers run validated SAS macros in SAS Viya (green shield);",
  "everything else is exploratory and marked as such.\n",
  paste0("- ", suggest("Give me the AE overview by arm")),
  paste0("- ", suggest("Top 10 preferred terms by arm, serious only")),
  paste0("- ", suggest("Median time to first TEAE by arm with the log-rank test")),
  paste0("- ", suggest("Any serious hepatic AEs in the high dose arm not seen on placebo?")),
  paste0("- ", suggest("Is the high dose arm safe enough to continue?")),
  sep = "\n")

# ---- Posit brand (posit-brand skill values) ---------------------------------
POSIT_BLUE   <- "#447099"
POSIT_GRAY   <- "#404041"
POSIT_ORANGE <- "#EE6331"
POSIT_NAVY   <- "#111C26"
BODY_GRAY    <- "#717171"
OFF_WHITE    <- "#F3F6F8"
ERROR_RED    <- "#D44000"
WARN_YELLOW  <- "#E7B10A"

app_css <- sprintf("
  .eyebrow { font-family: 'Source Code Pro', monospace; font-weight: 400;
             text-transform: uppercase; letter-spacing: .08em;
             font-size: .72rem; color: %s; margin: 0 0 .25rem 0; }
  .bslib-sidebar-layout > .sidebar { background: %s; }
  .run-list { max-height: 220px; overflow-y: auto; margin-bottom: .5rem;
              border: 1px solid #e4e9ee; border-radius: .5rem;
              background: #fff; padding: .25rem .5rem; }
  .run-group { margin-bottom: .35rem; }
  .run-qhdr { display: flex; align-items: center; gap: .3rem;
              font-weight: 700; font-size: .78rem; color: #404041;
              padding: .15rem .2rem; cursor: pointer; border-radius: .35rem; }
  .run-qhdr:hover { background: #F3F6F8; }
  .run-caret { flex: 0 0 auto; width: .8rem; color: #717171; font-size: .7rem; }
  .run-qtext { flex: 1 1 auto; min-width: 0; overflow: hidden;
               text-overflow: ellipsis; white-space: nowrap; }
  .run-sub { display: flex; align-items: center; cursor: pointer;
             padding: .2rem .4rem .2rem 1.1rem; border-radius: .35rem; }
  .run-sub:hover { background: #F3F6F8; }
  .run-sub.selected { background: #E5F0FC; }
  .run-dot { display: inline-block; width: .6rem; height: .6rem;
             border-radius: 50%%; margin-right: .45rem; flex: 0 0 auto; }
  .run-tool { font-family: 'Source Code Pro', monospace; font-size: .72rem;
              letter-spacing: .05em; color: %s; margin-right: .5rem; }
  .run-meta { font-size: .72rem; color: %s; }
  .status-strip { display: flex; align-items: center; gap: .6rem;
                  margin: .25rem 0 .5rem 0; flex-wrap: wrap; }
  .status-chip { color: #fff; font-size: .72rem; font-weight: 700;
                 padding: .15rem .6rem; border-radius: 999px; }
  .conn-pill { font-size: .72rem; color: %s; }
  .evidence-toolbar { display: flex; justify-content: flex-end; gap: .4rem;
                      margin-bottom: .5rem; }
  .evidence-toolbar .btn { font-size: .72rem; padding: .15rem .6rem; }
  pre.sas-code { background: %s; color: #f1f5f9; border-radius: .5rem;
                 padding: .75rem; max-height: 420px; overflow: auto;
                 font-size: .78rem; }
  pre.sas-code code { background: transparent; color: inherit; white-space: pre; }
  .log-view { font-family: 'Source Code Pro', monospace; font-size: .74rem;
              background: #fff; border: 1px solid #e4e9ee;
              border-radius: .5rem; padding: .6rem; max-height: 420px;
              overflow: auto; white-space: pre-wrap; }
  .log-line       { color: %s; }
  .log-line.err   { color: %s; font-weight: 700; }
  .log-line.warn  { color: %s; font-weight: 700; }
  .log-line.note  { color: %s; }
  .ods-frame { width: 100%%; height: 440px; border: 1px solid #e4e9ee;
               border-radius: .5rem; background: #fff; }
  .pool-list { font-size: .74rem; margin: 0; padding-left: 1rem; }
  .pool-list code { font-size: .72rem; }
", POSIT_BLUE, OFF_WHITE, POSIT_BLUE, BODY_GRAY, BODY_GRAY, POSIT_NAVY,
   POSIT_GRAY, ERROR_RED, "#8a5a00", BODY_GRAY)

HLJS <- "https://cdnjs.cloudflare.com/ajax/libs/highlight.js/11.9.0"

macro_files <- list.files("sas/macros", pattern = "\\.sas$", full.names = TRUE)
macro_versions <- vapply(macro_files, function(f) {
  src <- readLines(f, warn = FALSE)
  v <- regmatches(src, regexpr("Version\\s*:\\s*[0-9.]+", src))
  if (length(v) == 0) "?" else sub("Version\\s*:\\s*", "", v[1])
}, character(1))
names(macro_versions) <- sub("\\.sas$", "", basename(macro_files))

ui <- page_sidebar(
  title = "Safety Review Assistant",
  # commons_theme() carries the chat CSS/JS for the provenance marks; brand
  # colours are applied on top through app_css.
  theme = commons_theme(preset = "shiny"),
  fillable = TRUE,
  useBusyIndicators(),
  tags$head(
    tags$style(HTML(app_css)),
    tags$link(rel = "stylesheet", href = paste0(HLJS, "/styles/github-dark.min.css")),
    tags$script(src = paste0(HLJS, "/highlight.min.js")),
    tags$script(src = paste0(HLJS, "/languages/sas.min.js"))
  ),
  sidebar = sidebar(
    width = 520, position = "right", open = TRUE,
    div(
      p(class = "eyebrow", "Evidence"),
      uiOutput("conn_status"),
      p(class = "eyebrow", style = "margin-top:.75rem;", "Run history"),
      div(class = "run-list", uiOutput("run_list")),
      uiOutput("run_status"),
      navset_card_underline(
        id = "ev_tabs",
        nav_panel(
          "Code",
          div(class = "evidence-toolbar",
              tags$button(class = "btn btn-outline-secondary btn-sm",
                          onclick = paste0(
                            "navigator.clipboard.writeText(document.",
                            "getElementById('sas_code_block').innerText);",
                            "this.innerText='Copied';",
                            "setTimeout(()=>this.innerText='Copy',1200);"),
                          "Copy"),
              downloadButton("dl_code", "Download .sas",
                             class = "btn-outline-primary btn-sm")),
          uiOutput("sas_code_ui")
        ),
        nav_panel(
          "Result",
          div(class = "evidence-toolbar",
              downloadButton("dl_csv", "Download .csv",
                             class = "btn-outline-primary btn-sm")),
          DTOutput("sas_result")
        ),
        nav_panel(
          "Output",
          div(class = "evidence-toolbar",
              downloadButton("dl_ods", "Download .html",
                             class = "btn-outline-primary btn-sm")),
          uiOutput("sas_ods")
        ),
        nav_panel(
          "Log",
          div(class = "evidence-toolbar",
              checkboxInput("full_log", "Full log", value = FALSE, width = "auto"),
              downloadButton("dl_log", "Download .log",
                             class = "btn-outline-primary btn-sm")),
          uiOutput("sas_log")
        ),
        nav_panel(
          "Trusted pool",
          p(class = "small", style = paste0("color:", BODY_GRAY, ";"),
            "Validated SAS macros the agent may run. A green shield on an ",
            "answer means one of these produced it, on SAS Viya, from ADAM."),
          tags$ul(class = "pool-list",
            lapply(names(macro_versions), function(m)
              tags$li(tags$code(paste0("%", m)), " v", macro_versions[[m]]))),
          p(class = "small", style = paste0("color:", BODY_GRAY, ";margin-top:.5rem;"),
            "Blue mark: agent-written code backed by a verified quote from the ",
            "SAP conventions. Yellow mark: agent-written code, no verified ",
            "source -- route to a statistical programmer.")
        )
      )
    )
  ),
  # greeting (not messages=) is re-shown whenever the user starts a new chat
  chat_ui("chat", greeting = chat_greeting(WELCOME), fill = TRUE)
)

server <- function(input, output, session) {

  # -- Run history (from safety-review-assistant) ---------------------------------
  runs <- reactiveVal(list())     # newest first
  run_counter <- reactiveVal(0)
  sel_id <- reactiveVal(NULL)
  last_q <- reactiveVal("")
  expanded <- reactiveVal(numeric(0))
  last_group <- reactiveVal(list(q = NULL, key = NULL))

  record <- function(code, log, df, ods = NULL,
                     tool = "sas", status = "completed", secs = NA) {
    id <- isolate(run_counter()) + 1
    run_counter(id)
    q <- isolate(last_q())
    lg <- isolate(last_group())
    key <- if (identical(q, lg$q)) lg$key else id
    last_group(list(q = q, key = key))
    entry <- list(id = id, ts = Sys.time(), secs = secs, status = status,
                  tool = tool, question = q,
                  code = code, log = log, df = df, ods = ods)
    rs <- c(list(entry), isolate(runs()))
    if (length(rs) > MAX_RUNS) rs <- rs[seq_len(MAX_RUNS)]
    runs(rs)
    sel_id(id)
    nav_select("ev_tabs",
               if (!is.null(ods)) "Output"
               else if (!is.null(df)) "Result"
               else "Log",
               session = session)
  }

  current_run <- reactive({
    rs <- runs()
    req(length(rs) > 0)
    ids <- vapply(rs, function(r) r$id, numeric(1))
    i <- match(sel_id() %||% ids[1], ids)
    rs[[if (is.na(i)) 1 else i]]
  })

  output$run_list <- renderUI({
    rs <- runs()
    if (!length(rs))
      return(tags$small(style = paste0("color:", BODY_GRAY, ";"),
                        "No runs yet -- ask a question."))
    dot <- function(s) switch(s, completed = POSIT_BLUE, error = ERROR_RED,
                              timeout = WARN_YELLOW, BODY_GRAY)
    sel <- sel_id() %||% rs[[1]]$id
    click_js <- function(id) sprintf(
      "Shiny.setInputValue('run_sel', %d, {priority: 'event'})", id)
    qs <- vapply(rs, function(r) {
      q <- r$question %||% ""
      paste(as.character(unlist(q)), collapse = " ")
    }, "")
    grp <- cumsum(c(TRUE, utils::head(qs, -1) != utils::tail(qs, -1)))
    tagList(lapply(split(seq_along(rs), grp), function(ix) {
      q <- qs[ix[1]]
      if (!nzchar(q)) q <- paste0("[", rs[[ix[1]]]$tool, "]")
      key <- rs[[ix[length(ix)]]]$id
      head_id <- rs[[ix[1]]]$id
      open <- key %in% expanded()
      div(class = "run-group",
          div(class = "run-qhdr", title = q,
              onclick = sprintf(
                "Shiny.setInputValue('grp_toggle', {key: %d, head: %d, nonce: Math.random()}, {priority: 'event'})",
                key, head_id),
              tags$span(class = "run-caret",
                        if (open) HTML("&#9662;") else HTML("&#9656;")),
              tags$span(class = "run-qtext", q)),
          if (open) lapply(ix, function(i) {
            r <- rs[[i]]
            div(class = paste("run-sub", if (identical(r$id, sel)) "selected"),
                onclick = click_js(r$id),
                tags$span(class = "run-dot",
                          style = paste0("background:", dot(r$status), ";")),
                tags$span(class = "run-tool", toupper(r$tool)),
                tags$span(class = "run-meta",
                          sprintf("%s · %s · %s", format(r$ts, "%H:%M:%S"),
                                  if (is.na(r$secs)) "?" else paste0(r$secs, "s"),
                                  r$status)))
          }))
    }))
  })
  observeEvent(input$run_sel, sel_id(as.numeric(input$run_sel)))
  observeEvent(input$grp_toggle, {
    key <- as.numeric(input$grp_toggle$key)
    ex <- expanded()
    if (key %in% ex) {
      expanded(setdiff(ex, key))
    } else {
      expanded(c(ex, key))
      sel_id(as.numeric(input$grp_toggle$head))
    }
  })

  output$run_status <- renderUI({
    rs <- runs()
    if (!length(rs)) return(NULL)
    r <- current_run()
    chip_bg <- switch(r$status, completed = POSIT_BLUE, error = ERROR_RED,
                      timeout = WARN_YELLOW, BODY_GRAY)
    chip_fg <- if (identical(r$status, "timeout")) POSIT_NAVY else "#fff"
    div(class = "status-strip",
        tags$span(class = "status-chip",
                  style = sprintf("background:%s;color:%s;", chip_bg, chip_fg),
                  toupper(r$status)),
        tags$span(class = "run-tool", toupper(r$tool)),
        tags$span(class = "run-meta",
                  sprintf("run #%d · %s · %s", r$id, format(r$ts, "%H:%M:%S"),
                          if (is.na(r$secs)) "" else paste0(r$secs, "s"))))
  })

  # -- Connect to Viya (per viewer, retryable) ---------------------------------------
  h_rv <- reactiveVal(NULL)
  conn_error <- reactiveVal(NULL)
  con_rv <- reactiveVal(NULL)       # DuckDB snapshot for commons' ad-hoc SQL

  # Hand the measures (which commons runs inside this session) the viewer's
  # compute session and the evidence recorder. See sra_ctx() in
  # measures/safety.R.
  session$userData$viya_h <- function() isolate(h_rv())
  session$userData$record <- record

  connect_viya <- function() {
    conn_error(NULL)
    withProgress(message = "Connecting to SAS Viya...", value = 0.2, {
      tryCatch({
        h <- get_viya_session()
        setProgress(0.5, detail = "Assigning ADaM library")
        assign_adam_lib(h)
        h_rv(h)
        setProgress(0.75, detail = "Snapshotting ADAM.ADSL / ADAM.ADAE for ad-hoc SQL")
        old <- isolate(con_rv())
        if (!is.null(old)) try(close_connection(old), silent = TRUE)
        con_rv(make_connection(h))
      }, error = function(e) conn_error(conditionMessage(e)))
    })
  }
  connect_viya()
  observeEvent(input$retry_conn, connect_viya())
  session$onSessionEnded(function() {
    h <- isolate(h_rv())
    if (!is.null(h)) try(viya_end(h), silent = TRUE)
    con <- isolate(con_rv())
    if (!is.null(con)) try(close_connection(con), silent = TRUE)
  })

  output$conn_status <- renderUI({
    h <- h_rv()
    if (!is.null(h)) {
      tags$small(class = "conn-pill",
                 tags$span(class = "run-dot", style = paste0("background:", POSIT_BLUE, ";")),
                 sprintf("Connected: %s (session %s) · library ADAM", h$base,
                         substr(h$session, 1, 8)))
    } else {
      tagList(
        tags$small(class = "conn-pill", style = paste0("color:", ERROR_RED, ";"),
                   paste("Viya connection failed:", conn_error() %||% "connecting...")),
        actionButton("retry_conn", "Retry connection",
                     class = "btn-sm btn-warning w-100 mt-1")
      )
    }
  })

  # -- The commons agent (one per session, built once Viya is reachable) --------------
  # make_agent() needs the DuckDB snapshot, which needs the viewer's Viya
  # session, so the agent is created on first successful connection and the
  # chat server is wired up exactly once.
  observeEvent(con_rv(), {
    agent <- make_agent(con_rv())
    if (EXTRA_SAS_TOOLS) {
      for (t in make_tools(function() isolate(h_rv()), record)) agent$register_tool(t)
    }
    commons_server("chat", agent)
  }, once = TRUE, ignoreNULL = TRUE)

  observeEvent(input$chat_user_input, {
    # shinychat may deliver a list (content + metadata) rather than a string
    q <- input$chat_user_input
    if (is.list(q)) q <- q$content %||% q$text %||% unlist(q)[1]
    last_q(trimws(paste(as.character(q), collapse = " ")))  # label evidence runs
    if (is.null(isolate(h_rv()))) {
      chat_append("chat", paste(
        "I can't reach SAS Viya right now",
        if (!is.null(isolate(conn_error())))
          paste0("(", isolate(conn_error()), ")") else "",
        "- press 'Retry connection' in the sidebar."))
    }
  })

  # -- Evidence panel -------------------------------------------------------------------
  output$sas_code_ui <- renderUI({
    r <- current_run()
    tagList(
      tags$pre(class = "sas-code",
               tags$code(id = "sas_code_block", class = "language-sas", r$code)),
      tags$script(HTML(
        "if (window.hljs) { var el = document.getElementById('sas_code_block');
           if (el) hljs.highlightElement(el); }"))
    )
  })

  output$sas_result <- renderDT({
    r <- current_run()
    # shiny::validate, explicitly: library(jsonlite) masks validate().
    shiny::validate(shiny::need(!is.null(r$df), "This run returned no result table."))
    datatable(r$df, rownames = FALSE, class = "compact stripe hover",
              options = list(pageLength = 8, scrollX = TRUE, dom = "tip"))
  })

  output$sas_ods <- renderUI({
    r <- current_run()
    if (is.null(r$ods))
      return(tags$small(style = paste0("color:", BODY_GRAY, ";"),
                        "This run produced no ODS output."))
    tagList(lapply(seq_along(r$ods), function(i) {
      tagList(
        if (length(r$ods) > 1) p(class = "eyebrow", names(r$ods)[i]),
        tags$iframe(class = "ods-frame", srcdoc = r$ods[[i]])
      )
    }))
  })

  output$sas_log <- renderUI({
    r <- current_run()
    if (is.null(r$log)) return(tags$small("No log."))
    lines <- strsplit(r$log, "\n")[[1]]
    if (!isTRUE(input$full_log)) lines <- utils::tail(lines, 120)
    div(class = "log-view", lapply(lines, function(l) {
      cls <- if (startsWith(l, "ERROR")) "log-line err"
        else if (startsWith(l, "WARNING")) "log-line warn"
        else if (startsWith(l, "NOTE")) "log-line note"
        else "log-line"
      div(class = cls, l)
    }))
  })

  # -- Downloads ------------------------------------------------------------------------------
  stamp <- function(r, ext) sprintf("safety-review_run%02d_%s.%s", r$id,
                                    format(r$ts, "%Y%m%d-%H%M%S"), ext)
  output$dl_code <- downloadHandler(
    filename = function() stamp(current_run(), "sas"),
    content = function(f) writeLines(current_run()$code, f))
  output$dl_csv <- downloadHandler(
    filename = function() stamp(current_run(), "csv"),
    content = function(f) {
      r <- current_run(); req(!is.null(r$df))
      utils::write.csv(r$df, f, row.names = FALSE)
    })
  output$dl_ods <- downloadHandler(
    filename = function() stamp(current_run(), "html"),
    content = function(f) {
      r <- current_run(); req(!is.null(r$ods))
      writeLines(paste(unlist(r$ods), collapse = "\n<hr style='margin:2rem 0;'>\n"), f)
    })
  output$dl_log <- downloadHandler(
    filename = function() stamp(current_run(), "log"),
    content = function(f) writeLines(current_run()$log %||% "", f))
}

shinyApp(ui, server)
