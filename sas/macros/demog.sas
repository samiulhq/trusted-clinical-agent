/*----------------------------------------------------------------------
  %demog  -  Demographics and baseline characteristics by arm
  Version : 1.0.4        Validated : 2026-02-02 (Biostat QC log BQ-0398)
  Output  : WORK.DEMOG_NUM  (variable, trt01a, n, mean, sd, median, min, max)
            WORK.DEMOG_CAT  (variable, category, trt01a, n, bign, pct)

  Parameters
    pop   ADSL population flag. Default SAFFL.
----------------------------------------------------------------------*/
%macro demog(pop=SAFFL);

  data work._adsl;
    set adam.adsl;
    where &pop = 'Y';
  run;

  /* continuous: AGE */
  proc summary data=work._adsl nway;
    class trt01a;
    var age;
    output out=work.demog_num(drop=_type_ _freq_)
      n=n mean=mean std=sd median=median min=min max=max;
  run;

  data work.demog_num;
    length variable $20;
    set work.demog_num;
    variable = 'AGE';
  run;

  /* categorical: SEX, RACE, AGEGR1 */
  proc sql;
    create table work._denom as
      select trt01a, count(distinct usubjid) as bign
      from work._adsl group by trt01a;
  quit;

  %macro _cat(var);
    proc sql;
      create table work._c_&var as
        select "&var" as variable length=20,
               a.&var as category length=60,
               a.trt01a,
               count(distinct a.usubjid) as n,
               d.bign,
               100 * calculated n / d.bign as pct format=6.1
        from work._adsl as a
        left join work._denom as d on a.trt01a = d.trt01a
        group by a.&var, a.trt01a, d.bign;
    quit;
  %mend _cat;

  %_cat(sex)
  %_cat(race)
  %_cat(agegr1)

  data work.demog_cat;
    set work._c_sex work._c_race work._c_agegr1;
  run;

  proc print data=work.demog_num noobs; title "Age by arm (&pop = Y)"; run;
  proc print data=work.demog_cat noobs; title "Sex / race / age group by arm (&pop = Y)"; run;
  title;

  proc datasets lib=work nolist;
    delete _adsl _denom _c_sex _c_race _c_agegr1;
  quit;

%mend demog;
