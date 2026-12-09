/*----------------------------------------------------------------------
  %km  -  Kaplan-Meier analysis of time to first treatment-emergent AE
  Version : 2.1.0        Validated : 2026-04-07 (Biostat QC log BQ-0431)
  Library : ADAM (read-only)
  Output  : WORK.KM_QUARTILES  (trt01a, percent, estimate, lowerlimit, upperlimit)
            WORK.KM_HOMTESTS   (test, chisq, df, probchisq)
            WORK.KM_SURVPLOT   (trt01a, time, survival, atrisk, censored)

  The time-to-event dataset is derived HERE from ADAM.ADAE + ADAM.ADSL
  (no ADTTE in the library): AVAL = study day of first TEAE; subjects
  with no TEAE are censored at their treatment duration (TRTDURD, else
  TRTEDT - TRTSDT + 1). CNSR = 1 means censored (ADaM convention), so
  the TIME statement reads aval*cnsr(1). PROC LIFETEST product-limit
  estimates; log-rank and Wilcoxon homogeneity tests across arms.

  Parameters
    pop   ADSL population flag. Default SAFFL.
----------------------------------------------------------------------*/
%macro km(pop=SAFFL);

  proc sql noprint;
    create table work._first as
      select usubjid, min(astdy) as first_dy
      from adam.adae
      where trtemfl = 'Y' and astdy >= 1
      group by usubjid;

    create table work._adtte as
      select s.usubjid,
             s.trt01a,
             coalesce(f.first_dy,
                      coalesce(s.trtdurd, s.trtedt - s.trtsdt + 1), 1) as aval,
             case when f.first_dy is null then 1 else 0 end as cnsr
      from adam.adsl as s
      left join work._first as f on s.usubjid = f.usubjid
      where s.&pop = 'Y';
  quit;

  ods graphics on;
  ods output Quartiles    = work._q
             HomTests     = work._h
             SurvivalPlot = work._s;

  proc lifetest data=work._adtte method=km plots=survival(atrisk);
    time aval * cnsr(1);
    strata trt01a;
    title "Time to first TEAE - Kaplan-Meier (&pop = Y)";
  run;
  title;

  ods output close;

  /* Quartiles carries the STRATA variable as a column of the same name */
  data work.km_quartiles;
    set work._q;
    keep trt01a percent estimate lowerlimit upperlimit;
  run;

  data work.km_homtests;
    set work._h;
    keep test chisq df probchisq;
  run;

  data work.km_survplot;
    set work._s;
    length trt01a $40;
    trt01a = strip(scan(stratum, 2, '='));
    if missing(trt01a) then trt01a = stratum;
    keep trt01a time survival atrisk censored;
  run;

  proc datasets lib=work nolist; delete _first _adtte _q _h _s; quit;

%mend km;
