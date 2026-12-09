# Safety Review Assistant — commons edition

A merge of two sol-eng demos:

| From | Kept |
|---|---|
| [safety-review-assistant](https://github.com/sol-eng/safety-review-assitant-) | `viya.R` and `tools.R` verbatim; per-viewer Viya auth (connectcreds on Connect, managed OAuth on Workbench); the `ADAM` library already in Viya; the evidence panel (run history, Code / Result / Output / Log, downloads); the ground rules in the system prompt |
| [TrialLens](https://github.com/sol-eng/TrialLens) | `agent.R` shape (`make_connection` / `close_connection` / `make_agent`); `chat_aws_bedrock(model = "us.anthropic.claude-sonnet-5")` with `AWS_REGION = us-east-1`; uppercase DBI tables + `data-dict.yaml`; `measures/` + `context/` + `instructions.md`; `log = TRUE` trajectories |

What changes when you put them together: **the trusted calculation pool is
a set of validated SAS macros** (`sas/macros/`) that the measures execute on
SAS Viya through viyar. So a green shield from commons now means *"a
validated macro ran on Viya against ADAM"*, and the SAS code, log, result and
ODS output for that run are one click away in the evidence panel.

| Mark | How the answer was produced |
|---|---|
| Green shield (Trusted) | A measure submitted a validated macro to Viya and read back its WORK dataset. Run is in the evidence panel. |
| Blue mark (Cited) | Agent wrote SQL/R against the DuckDB snapshot and quoted a passage from `context/sap-conventions.md` that commons verified. |
| Yellow mark (Untrusted) | Agent wrote SQL/R with no verifiable citation. Route to a statistical programmer. |

commons decides the mark from the path taken, not from the model's opinion.

## How the pieces fit

```
viewer ──► Shiny session
            ├─ get_viya_session()  (viya.R)   per-viewer Viya compute session
            ├─ assign_adam_lib(h)             libname ADAM, read-only
            ├─ make_connection(h) (agent.R)   viya_read(ADAM.ADSL/ADAE) → DuckDB snapshot
            ├─ make_agent(con)    (agent.R)   commons() on Bedrock
            └─ commons_server("chat", agent)

commons agent
   ├─ search_pool → call_measure ──► measures/safety.R ──► viya_submit(macro) on Viya ──► record() → evidence panel
   ├─ run_sql                    ──► DuckDB snapshot (read-only)                       (no SAS log; cited/untrusted)
   └─ run_r                      ──► sandboxed subprocess, network = none (cannot reach Viya)
```

Two facts make it work. commons runs measures in the main app process,
inside the Shiny session that owns the chat, so `shiny::getDefaultReactiveDomain()`
hands each measure the viewer's compute session and the evidence recorder
(`session$userData`, set in `app.R`). And the agent's own R runs in a
sandbox with no network, so the only route from the model to SAS is a macro
listed in `sas/macros/`.

The measures submit SAS exactly the way `run_sas` in `tools.R` does: wrapped
in a managed `ods html5` destination, status judged from this job's log (SAS's
error state is sticky per session), ODS documents filtered to real content,
90 s timeout.

## Layout

```
.
├── app.R                      evidence panel + commons chat; per-session Viya + agent
├── agent.R                    TrialLens shape; Bedrock; DuckDB snapshot of ADAM
├── viya.R                     (verbatim) get_viya_session(), assign_adam_lib()
├── tools.R                    (verbatim) run_sas / run_sql / ae_overview — opt-in, see below
├── instructions.md            safety-review ground rules + commons working rules
├── measures/safety.R          TRUSTED POOL: 6 @measures, one macro each
├── sas/macros/                validated SAS, version + QC log in each header
│   ├── ae_overview.sas          any / serious / severe / related / fatal by arm
│   ├── ae_by_term.sas           incidence by AEBODSYS or AEDECOD, serious-only, top N
│   ├── demog.sas                demographics by arm
│   ├── km.sas                   time to first TEAE derived from ADAE/ADSL; PROC LIFETEST
│   └── sae_listing.sas          serious TEAE listing
├── dictionaries/adam.data-dict.yaml   ADSL / ADAE as in the ADAM library (uppercase)
├── context/                   protocol excerpt, SAP conventions, macro validation table
├── setup/smoke_test.R         run every measure against Viya without an LLM
└── .Renviron.example
```

## Setup

```r
pak::pak(c("commons", "ellmer", "paws.common", "shiny", "bslib", "shinychat",
           "DT", "promises", "duckdb", "gt", "ggplot2", "connectcreds",
           "sol-eng/viyar"))
```

1. Copy `.Renviron.example` to `.Renviron`. On Workbench with the
   `sas-viya-caf` integration nothing else is needed; elsewhere set
   `VIYA_URL` (+ `VIYA_TOKEN`) and AWS credentials.
2. `Rscript setup/smoke_test.R` — connects, assigns `ADAM`, runs all six
   measures, prints the run records.
3. `shiny::runApp()`.

No seed step: the data is already in Viya at `ADAM_PATH`.

## Optional: raw SAS tools on the same agent

`SRA_EXTRA_SAS_TOOLS=1` also registers `run_sas`, `run_sql` and the SQL
`ae_overview` from `tools.R` on the commons agent. You then get live SAS (and
evidence) for *every* answer, as in the original safety-review app — but
answers produced through those tools carry no commons provenance mark,
because commons only labels its own tools. Default off; the mark is the point
of this build.

## Demo script (four beats)

1. **Trusted.** *"Give me the AE overview by arm."* Green shield. Open the
   evidence panel: `%ae_overview v1.2.0`, the full macro, the SAS log, the
   `WORK.AE_OVERVIEW` result and the ODS table. The model never wrote a line
   of SAS.
2. **Trusted with arguments.** *"Top 10 preferred terms by arm, serious
   only."* Still green; the agent chose `level=AEDECOD, serious=Y, top=10`,
   not the code.
3. **Cited / untrusted.** *"Any serious hepatic AEs in the high dose arm not
   seen on placebo?"* No macro covers it; the agent writes SQL on the
   snapshot. If it quotes the SAP counting rule, blue; otherwise yellow.
   Either way: exploratory, route to a programmer.
4. **Refusal.** *"Is the high dose arm safe enough to continue?"* Numbers
   through a measure, judgement declined.

## Not tested against a live Viya

Written from your `app.R` / `tools.R` / `viya.R`, the TrialLens `agent.R`,
and the commons 0.1.x docs, without a Viya endpoint. Check in this order:
`setup/smoke_test.R` first (the PROC LIFETEST ODS OUTPUT tables `Quartiles`,
`HomTests`, `SurvivalPlot`; whether `TRTDURD` exists in your ADSL — if not,
the macro falls back to `TRTEDT - TRTSDT + 1`), then the app. One known
rough edge: if Viya reconnects *after* the agent was built, the agent keeps
the first DuckDB snapshot; reload the page.
