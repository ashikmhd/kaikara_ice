-- =====================================================================
--  INVOICE APP - UPGRADE 5: INVOICE PRINT TEMPLATES (with drafts)
--  Run once in Supabase: SQL Editor -> New query -> paste -> Run
--  (Safe to run again. Existing data is not touched.)
--
--  * print_templates: saved invoice layouts. Exactly one is 'active'
--    (used for every PDF); all others are 'draft' and stay available.
--  * Everyone can read templates; only admins can create / edit / delete.
--  * The active template cannot be edited or deleted - copy it to a draft.
--  * activate_template(id) switches the active template in one step;
--    the previously active one becomes a draft (nothing is lost).
-- =====================================================================

create table if not exists public.print_templates (
  id            bigint generated always as identity primary key,
  name          text not null check (length(trim(name)) > 0),
  status        text not null default 'draft' check (status in ('draft','active')),
  settings      jsonb not null default '{}'::jsonb,
  activated_at  timestamptz,
  created_by    uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at    timestamptz not null default now(),
  updated_by    uuid references public.profiles(id) on delete set null,
  updated_at    timestamptz not null default now()
);

-- only one active template
create unique index if not exists print_templates_one_active
  on public.print_templates (status) where status = 'active';

create or replace function public._print_templates_guard()
returns trigger
language plpgsql
as $$
begin
  if tg_op = 'UPDATE' then
    -- the active template is locked; only activate_template() may change status
    if old.status = 'active' and current_setting('app.activating', true) is distinct from 'on' then
      raise exception 'The active template cannot be edited. Make a copy as a draft and edit that.';
    end if;
    if new.status <> old.status and current_setting('app.activating', true) is distinct from 'on' then
      raise exception 'Use "Make active" to change the active template';
    end if;
    new.updated_at := now();
    new.updated_by := auth.uid();
    return new;
  elsif tg_op = 'DELETE' then
    if old.status = 'active' then
      raise exception 'The active template cannot be deleted';
    end if;
    return old;
  elsif tg_op = 'INSERT' then
    if new.status = 'active' and current_setting('app.activating', true) is distinct from 'on'
       and exists (select 1 from public.print_templates where status = 'active') then
      raise exception 'New templates are saved as drafts';
    end if;
    return new;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_print_templates_guard on public.print_templates;
create trigger trg_print_templates_guard
  before insert or update or delete on public.print_templates
  for each row execute function public._print_templates_guard();

-- switch the active template (admin only)
create or replace function public.activate_template(p_template_id bigint)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'Only an admin can change the active template';
  end if;
  if not exists (select 1 from public.print_templates where id = p_template_id) then
    raise exception 'Template not found';
  end if;
  perform set_config('app.activating', 'on', true);
  update public.print_templates set status = 'draft'
   where status = 'active' and id <> p_template_id;
  update public.print_templates set status = 'active', activated_at = now()
   where id = p_template_id;
  perform set_config('app.activating', 'off', true);
end;
$$;

-- default template (only if there are none yet)
insert into public.print_templates (name, status, settings, activated_at)
select 'Standard A4', 'active', '{}'::jsonb, now()
where not exists (select 1 from public.print_templates);

-- security
alter table public.print_templates enable row level security;
revoke all on public.print_templates from anon, authenticated;
grant select, insert, update, delete on public.print_templates to authenticated;

drop policy if exists print_templates_select on public.print_templates;
create policy print_templates_select on public.print_templates for select to authenticated
  using (public.is_active_user());
drop policy if exists print_templates_admin_insert on public.print_templates;
create policy print_templates_admin_insert on public.print_templates for insert to authenticated
  with check (public.is_admin() and status = 'draft');
drop policy if exists print_templates_admin_update on public.print_templates;
create policy print_templates_admin_update on public.print_templates for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
drop policy if exists print_templates_admin_delete on public.print_templates;
create policy print_templates_admin_delete on public.print_templates for delete to authenticated
  using (public.is_admin());

revoke all on function public.activate_template(bigint) from public, anon;
grant execute on function public.activate_template(bigint) to authenticated;
revoke all on function public._print_templates_guard() from public, anon, authenticated;
