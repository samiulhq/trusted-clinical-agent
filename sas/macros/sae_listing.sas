/*----------------------------------------------------------------------
  %sae_listing  -  Listing of serious treatment-emergent adverse events
  Version : 1.1.0        Validated : 2026-03-18 (Biostat QC log BQ-0412)
  Library : ADAM (read-only)   Output : WORK.SAE_LISTING

  One row per serious TEAE record. Sorted by arm, subject, study day.

  Parameters
    pop   ADSL population flag. Default SAFFL.
    arm   Optional TRTA value to restrict to a single arm.
----------------------------------------------------------------------*/
%macro sae_listing(pop=SAFFL, arm=);

  proc sql;
    create table work.sae_listing as
      select a.trta as trt01a length=40,
             a.usubjid,
             s.age, s.sex,
             a.aebodsys, a.aedecod,
             a.astdy, a.aendy,
             a.aesev, a.aerel, a.aeout
      from adam.adae as a
      inner join adam.adsl as s on a.usubjid = s.usubjid
      where a.trtemfl = 'Y' and a.aeser = 'Y' and s.&pop = 'Y'
        %if %length(&arm) > 0 %then %do; and a.trta = "&arm" %end;
      order by a.trta, a.usubjid, a.astdy;
  quit;

  proc print data=work.sae_listing noobs;
    title "Serious TEAEs (&pop = Y %if %length(&arm) > 0 %then , arm=&arm;)";
  run;
  title;

%mend sae_listing;
