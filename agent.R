# agent.R -- constructor for the commons safety-review agent (SAS Viya)
#
# Shape follows sol-eng/TrialLens (make_connection / close_connection /
# make_agent, Bedrock via chat_aws_bedrock). The difference is the data
# backend: the ADaM library already lives in SAS Viya (ADAM.ADSL, ADAM.ADAE),
# so the commons data source is a per-session DuckDB snapshot pulled with
# viya_read() under the *viewer's* Viya identity, while the trusted
# calculations (measures/safety.R) run validated SAS macros on Viya itself.
# Uppercase table names so one dictionary and one set of measures serve
# both the snapshot and the SAS library.

library(commons)
library(ellmer)

Sys.setenv(AWS_REGION = "us-east-1")

# Snapshot the governed ADaM tables from the viewer's Viya compute session
# into an in-process DuckDB. commons runs the agent's ad-hoc SQL here
# (read-only); the SAS library itself is never touched by model-written SQL.
make_connection <- function(h) {
  con <- DBI::dbConnect(duckdb::duckdb())
  adsl <- viya_read(h, "ADAM", "ADSL", max_rows = 50000)
  adae <- viya_read(h, "ADAM", "ADAE", max_rows = 200000)
  names(adsl) <- toupper(names(adsl))
  names(adae) <- toupper(names(adae))
  DBI::dbWriteTable(con, "ADSL", as.data.frame(adsl))
  DBI::dbWriteTable(con, "ADAE", as.data.frame(adae))
  con
}

# Disconnects a connection made by make_connection(). DuckDB needs
# shutdown = TRUE to fully release its file lock. Safe to call from
# session$onSessionEnded(), where errors are otherwise swallowed.
close_connection <- function(con) {
  DBI::dbDisconnect(con, shutdown = TRUE)
}

make_agent <- function(con) {
  adam <- data_source(
    con,
    tables = c("ADSL", "ADAE"),
    dictionary = "dictionaries/adam.data-dict.yaml"
  )

  commons(
    client = chat_aws_bedrock(model = "us.anthropic.claude-sonnet-5"),
    data_sources = list(adam = adam),
    semantic_layer = semantic_layer("measures/safety.R"),
    context_layer = context_layer(files = c(
      "context/protocol-excerpt.md",
      "context/sap-conventions.md",
      "context/trusted-sas-pool.md"
    )),
    instructions = "instructions.md",
    # Audit loop: full trajectories to OpenTelemetry. On Connect the admin
    # must also enable content observability; without an exporter this is
    # harmless locally. Review in Workbench with trajectory_read()/
    # trajectory_review().
    log = TRUE
  )
}
