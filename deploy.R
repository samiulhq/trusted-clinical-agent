# deploy.R -- publish the Safety Review Assistant (commons edition) to Connect
#
#   Rscript deploy.R          (from the project root, with rsconnect configured)
#
# What Connect needs, set up once on the content item after the first deploy:
#   * The SAS Viya OAuth integration attached, so connectcreds hands each
#     viewer their own Viya token (viya.R).
#   * Env vars: VIYA_URL, ADAM_PATH (viya.R defaults are the CAF cluster),
#     AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY (+ AWS_SESSION_TOKEN) for
#     Bedrock, and OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT=true
#     if the admin has enabled content observability (agent.R sets
#     log = TRUE, as TrialLens does).
#   * viyar is not on CRAN: either add sol-eng/viyar as a git source on
#     Package Manager, or rely on the Remotes: field in DESCRIPTION with
#     outbound GitHub access from Connect.
#
# No pre-deploy prewarm here: the agent is built per viewer session (it needs
# the viewer's Viya token to snapshot ADAM), and commons_server() warms the
# context index during post-startup idle time on its own.

library(rsconnect)

app_files <- c(
  "app.R", "agent.R", "viya.R", "tools.R",
  "instructions.md", "DESCRIPTION",
  list.files("measures",     full.names = TRUE),
  list.files("sas/macros",   full.names = TRUE),
  list.files("dictionaries", full.names = TRUE),
  list.files("context",      full.names = TRUE),
  list.files("www",          full.names = TRUE)
)
app_files <- app_files[file.exists(app_files)]

deployApp(
  appDir      = ".",
  appName     = "safety-review-commons",
  appTitle    = "Safety Review Assistant (commons + SAS Viya)",
  appFiles    = app_files,
  envVars     = c(
    "VIYA_URL", "ADAM_PATH",
    "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN",
    "OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT"
  ),
  forceUpdate = TRUE
)
