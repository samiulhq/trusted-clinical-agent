/*----------------------------------------------------------------------
  %ae_by_term  -  TEAE incidence by MedDRA term and treatment arm
  Version : 1.3.1        Validated : 2026-03-18 (Biostat QC log BQ-0412)
  Output  : WORK.AE_BY_TERM  (term, trt01a, n, bign, pct)

  Subject-level incidence: a subject contributes at most once to each
  term. Percent uses the population denominator from ADSL by TRT01A.

  Parameters
    pop      ADSL population flag. Default SAFFL.
    level    AEBODSYS (system organ class) or AEDECOD (preferred term).
    serious  Y to restrict to serious TEAEs. Default N.
    top      Keep the TOP most frequent terms overall (0 = all).
----------------------------------------------------------------------*/
%macro ae_by_term(pop=SAFFL, level=AEBODSYS, serious=N, top=0);

  %local lvl;
  %let lvl = %upcase(&level);
  %if &lvl ne AEBODSYS and &lvl ne AEDECOD %then %do;
    %put ERROR: [ae_by_term] level must be AEBODSYS or AEDECOD, got &level;
    %return;
  %end;

  proc sql noprint;
    create table work._denom as
      select trt01a, count(distinct usubjid) as bign
      from adam.adsl
      where &pop = 'Y'
      group by trt01a;

    create table work._inc as
      select a.&lvl as term length=200,
             a.trta as trt01a length=40,
             count(distinct a.usubjid) as n
      from adam.adae as a
      inner join adam.adsl as s on a.usubjid = s.usubjid
      where a.trtemfl = 'Y' and s.&pop = 'Y'
        %if %upcase(&serious) = Y %then %do; and a.aeser = 'Y' %end;
      group by a.&lvl, a.trta;

    /* overall rank for TOP n selection */
    create table work._rank as
      select term, sum(n) as n_all
      from work._inc
      group by term
      order by n_all desc, term;
  quit;

  data work._rank;
    set work._rank;
    rank = _n_;
  run;

  proc sql;
    create table work.ae_by_term as
      select i.term, i.trt01a, i.n, d.bign,
             100 * i.n / d.bign as pct format=6.1,
             r.rank
      from work._inc as i
      left join work._denom as d on i.trt01a = d.trt01a
      left join work._rank  as r on i.term   = r.term
      %if &top > 0 %then %do; where r.rank <= &top %end;
      order by r.rank, i.trt01a;
  quit;

  proc print data=work.ae_by_term noobs;
    title "TEAE incidence by &lvl (&pop = Y, serious=&serious, top=&top)";
  run;
  title;

  proc datasets lib=work nolist; delete _denom _inc _rank; quit;

%mend ae_by_term;
