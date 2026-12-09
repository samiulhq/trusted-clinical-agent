/*----------------------------------------------------------------------
  %ae_overview  -  Overall summary of treatment-emergent adverse events
  Version : 1.2.0        Validated : 2026-03-18 (Biostat QC log BQ-0412)
  Library : ADAM (read-only)   Output : WORK.AE_OVERVIEW

  One row per category x treatment arm: category, trt01a, n, bign, pct.
  Subject-level counts (a subject is counted once per category regardless
  of how many events qualify). Denominator (bign) is the number of
  subjects in the requested population flag from ADSL, by TRT01A.
  Categories match the AE overview tool in the safety-review assistant:
  any TEAE, serious, severe, drug-related (POSSIBLE/PROBABLE), fatal.

  Parameters
    pop   ADSL population flag variable. Default SAFFL.
----------------------------------------------------------------------*/
%macro ae_overview(pop=SAFFL);

  proc sql noprint;
    create table work._denom as
      select trt01a, count(distinct usubjid) as bign
      from adam.adsl
      where &pop = 'Y'
      group by trt01a;

    create table work._flags as
      select a.trta as trt01a length=40,
             a.usubjid,
             max(1)                                                    as any_teae,
             max(case when a.aeser = 'Y' then 1 else 0 end)            as serious,
             max(case when a.aesev = 'SEVERE' then 1 else 0 end)       as severe,
             max(case when a.aerel in ('POSSIBLE','PROBABLE')
                      then 1 else 0 end)                               as related,
             max(case when upcase(a.aeout) = 'FATAL' then 1 else 0 end) as fatal
      from adam.adae as a
      inner join adam.adsl as s
        on a.usubjid = s.usubjid
      where a.trtemfl = 'Y' and s.&pop = 'Y'
      group by a.trta, a.usubjid;
  quit;

  proc summary data=work._flags nway;
    class trt01a;
    var any_teae serious severe related fatal;
    output out=work._sums(drop=_type_ _freq_) sum=;
  run;

  proc transpose data=work._sums out=work._long(rename=(col1=n)) name=category;
    by trt01a;
    var any_teae serious severe related fatal;
  run;

  proc sql;
    create table work.ae_overview as
      select case l.category
               when 'any_teae' then '1. Subjects with at least one TEAE'
               when 'serious'  then '2. Subjects with at least one serious TEAE'
               when 'severe'   then '3. Subjects with at least one severe TEAE'
               when 'related'  then '4. Subjects with at least one drug-related TEAE'
               when 'fatal'    then '5. Subjects with a TEAE with fatal outcome'
             end as category length=60,
             l.trt01a,
             l.n,
             d.bign,
             100 * l.n / d.bign as pct format=6.1
      from work._long as l
      left join work._denom as d
        on l.trt01a = d.trt01a
      order by calculated category, l.trt01a;
  quit;

  /* Printed so the ODS html5 destination managed by the caller shows
     the table in the evidence panel as well */
  proc print data=work.ae_overview noobs label;
    title "TEAE overview by arm (&pop = Y)";
  run;
  title;

  proc datasets lib=work nolist; delete _denom _flags _sums _long; quit;

%mend ae_overview;
