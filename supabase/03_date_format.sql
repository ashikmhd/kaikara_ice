-- =====================================================================
--  INVOICE APP - UPGRADE 2: DATE FORMAT SETTING
--  Run once in Supabase: SQL Editor -> New query -> paste -> Run
--  (Safe to run again. Existing data is not touched.)
-- =====================================================================

alter table public.business_settings
  add column if not exists date_format text not null default 'DD/MM/YYYY';

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'business_settings_date_format_check') then
    alter table public.business_settings
      add constraint business_settings_date_format_check
      check (date_format in ('DD/MM/YYYY','DD-MM-YYYY','DD.MM.YYYY','DD MMM YYYY','MM/DD/YYYY','YYYY-MM-DD'));
  end if;
end $$;
