# The trusted SAS macro pool

The agent's trusted calculations are validated SAS macros maintained by the
Biostatistics programming group. They run on SAS Viya through a compute
session; the R measure layer only submits the macro and reads its output
dataset. Macro source lives in `sas/macros/` and is version-controlled; a
change to a macro requires QC re-execution and a new validation log entry
before it is promoted.

| Macro          | Version | Validated  | QC log  | Produces                              |
|----------------|---------|------------|---------|---------------------------------------|
| %ae_overview   | 1.2.0   | 2026-03-18 | BQ-0412 | AE overview (CSR Table 14.3.1.1)       |
| %ae_by_term    | 1.3.1   | 2026-03-18 | BQ-0412 | TEAE incidence by SOC / PT (14.3.1.2-3) |
| %demog         | 1.0.4   | 2026-02-02 | BQ-0398 | Demographics (CSR Table 14.1.2)        |
| %km            | 2.1.0   | 2026-04-07 | BQ-0431 | Time to first TEAE (derived from ADAE/ADSL): KM quartiles, log-rank, survival plot |
| %sae_listing   | 1.1.0   | 2026-03-18 | BQ-0412 | Serious TEAE listing (Listing 16.2.7)  |

All macros read from the SAS Viya library ADAM, which is the same governed
location the CSR tables are produced from. They apply the SAP conventions
(safety population by actual treatment, TRTEMFL = 'Y', subject-level
counting, drug-related = POSSIBLE/PROBABLE) exactly as the CSR does, so a
trusted answer from the agent matches the corresponding CSR table.

## What the trusted mark means

A green shield on an answer means a validated macro produced the numbers, on
SAS Viya, from the ADAM library. It does not mean the agent's interpretation
or wording has been reviewed, and it does not make the output a submission
deliverable. It means the calculation path is the qualified one.

Answers computed by agent-written SQL or R are exploratory. They may be
correct, and when they quote these conventions they carry a citation mark,
but they have not gone through QC and must be confirmed by a statistical
programmer before being used in any decision or document.
