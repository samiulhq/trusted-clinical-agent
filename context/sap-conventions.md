# Safety analysis conventions (SAP section 9.4, excerpt)

These are the governed definitions used by the validated SAS macros. Quote
them when an ad-hoc analysis follows them so the answer can be cited.

## Populations

The safety population comprises all randomised subjects who received at least
one dose of study drug. Safety analyses are presented by actual treatment
received (TRT01A), not by randomised arm. The safety population is the default
population for all adverse event summaries.

## Treatment-emergent adverse events

An adverse event is treatment-emergent if its onset date is on or after the
date of first dose and no more than 30 days after the date of last dose. Only
treatment-emergent adverse events (TRTEMFL = 'Y') are summarised in adverse
event tables; pre-treatment events appear in listings only.

## Counting rule

Adverse event incidence is summarised at the subject level. A subject is
counted once within each category (system organ class, preferred term, or
overview category) regardless of the number of events experienced. Percentages
use the number of subjects in the safety population within the treatment arm
as the denominator.

## Drug-related adverse events

An adverse event is considered drug-related when the investigator's causality
assessment is POSSIBLE or PROBABLE. Events assessed as REMOTE or NONE are
considered not related.

## Adverse events leading to discontinuation

An adverse event leads to discontinuation of study drug when the action taken
with study treatment is DRUG WITHDRAWN.

## Deaths

A death is attributed to an adverse event when the event outcome is FATAL.
All-cause deaths on study are identified by DTHFL = 'Y' in ADSL and may
include deaths not attributed to a specific adverse event.

## Time to first treatment-emergent adverse event

Time to first TEAE is calculated in days from the date of first dose to the
onset study day (ASTDY) of the first treatment-emergent adverse event.
Subjects with no treatment-emergent adverse event are censored at their
treatment duration (TRTDURD). The Kaplan-Meier product-limit method is used
to estimate the survival function; treatment arms are compared with the
log-rank test. CNSR = 1 denotes a censored observation.

## Dermatologic events

Dermatologic adverse events of special interest are identified by the
customised query CQ01NAM = 'DERMATOLOGIC EVENTS' in ADAE, not by system
organ class alone.

## Age subgroups

Age subgroup analyses use the categories <65, 65-80 and >80 years (AGEGR1).
Analyses described as "elderly" or "over 65" combine the 65-80 and >80
categories.
