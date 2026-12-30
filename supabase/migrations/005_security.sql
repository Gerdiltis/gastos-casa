-- =====================================================================
-- Gastos Casa · v1.3.1: endurecimiento de seguridad
-- Compatible con las apps v1.2 y v1.3 ya instaladas.
-- =====================================================================

-- ---------- 1. Permisos mínimos en tablas (RLS sigue filtrando filas) ----
-- Supabase da por defecto ALL a anon y authenticated; dejamos solo lo que usa la app.

revoke all on all tables    in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;

grant select on public.profiles, public.groups, public.group_members, public.categories,
                public.archive_batches, public.expenses, public.expense_splits,
                public.shopping_items, public.device_tokens, public.recurring_expenses to authenticated;
grant update (display_name) on public.profiles to authenticated;
grant update (name)         on public.groups   to authenticated;   -- ni invite_code ni created_by
grant insert, delete on public.categories, public.shopping_items to authenticated;
grant delete on public.group_members, public.expenses, public.device_tokens to authenticated;

-- Lo que se cree a partir de ahora no queda expuesto salvo grant explícito.
alter default privileges in schema public revoke all on tables    from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;
alter default privileges in schema public revoke all on functions from anon, authenticated;

-- ---------- 2. Límites de datos ------------------------------------------
-- Un nombre o icono gigante rompía los avisos (o la pantalla) del resto del grupo.

alter table public.profiles add constraint profiles_display_name_len
  check (char_length(display_name) between 1 and 40);
alter table public.categories add constraint categories_icon_len check (char_length(icon) between 1 and 32);
alter table public.categories add constraint categories_color_fmt check (color ~ '^#[0-9A-Fa-f]{6}$');
alter table public.device_tokens add constraint device_tokens_len check (char_length(token) between 1 and 4096);
-- 100 millones de euros: evita desbordar los saldos.
alter table public.expenses add constraint expenses_amount_max check (amount_cents <= 10000000000);
alter table public.recurring_expenses add constraint recurring_amount_max check (amount_cents <= 10000000000);
alter table public.recurring_expenses add constraint recurring_max_span check (end_date <= start_date + 18300);

-- El alta recorta el nombre en vez de fallar.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  insert into public.profiles (id, display_name)
  values (new.id, left(coalesce(nullif(trim(new.raw_user_meta_data->>'display_name'), ''),
                                nullif(split_part(new.email, '@', 1), ''), 'Usuario'), 40));
  return new;
end $$;

-- ---------- 3. La categoría tiene que ser del mismo grupo ----------------

alter table public.categories add constraint categories_id_group_key unique (id, group_id);
alter table public.expenses drop constraint expenses_category_id_fkey;
alter table public.expenses add constraint expenses_category_id_fkey
  foreign key (category_id, group_id) references public.categories(id, group_id) on delete set null (category_id);
alter table public.recurring_expenses drop constraint recurring_expenses_category_id_fkey;
alter table public.recurring_expenses add constraint recurring_expenses_category_id_fkey
  foreign key (category_id, group_id) references public.categories(id, group_id) on delete set null (category_id);

-- ---------- 4. Códigos de invitación -------------------------------------
-- Antes: 6 caracteres con random() (predecible). Ahora: 10 con generador criptográfico
-- (32^10 combinaciones; 256 es múltiplo de 32, así que no hay sesgo).

create or replace function public.gen_invite_code()
returns text language plpgsql volatile set search_path = public, pg_temp as $$
declare
  alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  b bytea;
  code text;
begin
  loop
    b := extensions.gen_random_bytes(10);
    code := '';
    for i in 0..9 loop
      code := code || substr(alphabet, 1 + get_byte(b, i) % 32, 1);
    end loop;
    exit when not exists (select 1 from public.groups where invite_code = code);
  end loop;
  return code;
end $$;

-- Renovar el código deja sin valor el anterior.
create or replace function public.rotate_invite_code(p_group_id uuid)
returns text language plpgsql security definer set search_path = public, pg_temp as $$
declare v_code text;
begin
  if not public.is_member(p_group_id) then raise exception 'No eres miembro del grupo'; end if;
  update public.groups set invite_code = public.gen_invite_code() where id = p_group_id
  returning invite_code into v_code;
  return v_code;
end $$;

-- Los códigos cortos existentes se sustituyen; los miembros actuales no notan nada.
update public.groups set invite_code = public.gen_invite_code() where char_length(invite_code) < 10;

-- ---------- 5. Recurrentes: quien ya no está en el grupo no participa -----

-- Al apuntar (resolve_recurring inserta el gasto con recurring_id) se vuelve a comprobar.
create or replace function public.check_recurring_expense()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if exists (select 1 from public.recurring_expenses r, unnest(r.participants || r.paid_by) u
             where r.id = new.recurring_id
               and not exists (select 1 from public.group_members m where m.group_id = r.group_id and m.user_id = u)) then
    raise exception 'Alguien de esta recurrencia ya no está en el grupo: edítala antes de apuntarla';
  end if;
  return new;
end $$;
drop trigger if exists expenses_recurring_members on public.expenses;
create trigger expenses_recurring_members before insert on public.expenses
  for each row when (new.recurring_id is not null) execute function public.check_recurring_expense();

create or replace function public.claim_recurring_due()
returns table (id uuid, group_id uuid, created_by uuid, description text, amount_cents bigint,
               next_date date, occurrence int, total int, group_name text)
language sql security definer set search_path = public, pg_temp as $$
  with due as (
    update public.recurring_expenses r set notified_on = public.madrid_today(), notify_count = r.notify_count + 1
    where r.active and r.next_date <= public.madrid_today()
      and (r.notified_on is null or r.notified_on < public.madrid_today())
      and r.notify_count < 3
      -- Quien dejó el grupo no sigue recibiendo sus datos.
      and exists (select 1 from public.group_members m where m.group_id = r.group_id and m.user_id = r.created_by)
    returning r.*
  )
  select d.id, d.group_id, d.created_by, d.description, d.amount_cents, d.next_date, d.occurrence + 1,
         public.recurring_total(d.start_date, d.end_date, d.frequency), g.name
  from due d join public.groups g on g.id = d.group_id;
$$;

-- ---------- 6. Permisos de ejecución -------------------------------------
-- "revoke ... from anon" no bastaba: PUBLIC conserva EXECUTE por defecto.

do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig, p.proname, p.prosecdef
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.proowner = 'postgres'::regrole
      and p.prokind = 'f' and p.prorettype <> 'event_trigger'::regtype
      and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
    execute format('alter function %s set search_path = public, pg_temp', f.sig);
    if f.proname in ('is_member', 'shares_group_with', 'create_group', 'join_group', 'rotate_invite_code',
                     'add_expense', 'update_expense', 'group_balances', 'archive_group_expenses', 'register_device',
                     'create_recurring_expense', 'update_recurring', 'stop_recurring', 'resolve_recurring') then
      execute format('grant execute on function %s to authenticated', f.sig);
    elsif f.proname = 'ping' then
      execute format('grant execute on function %s to anon, authenticated', f.sig);
    elsif f.proname in ('notify_webhook_secret', 'claim_recurring_due') then
      execute format('grant execute on function %s to service_role', f.sig);
    end if;
  end loop;
end $$;
