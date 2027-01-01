-- =====================================================================
-- Gastos Casa · v1.4.1: avisos, salida del grupo y archivado
-- Compatible con las apps ya instaladas. No modifica datos.
-- =====================================================================

-- ---------- 1. Avisos: solo por ediciones de verdad ----------------------
-- Borrar una categoría mandaba un aviso por cada gasto que la usaba. Además, la
-- llamada espera 30 s: la función tarda más de 5 s cuando arranca en frío.

create or replace function public.notify_expense_change()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_secret text;
  v_row public.expenses;
begin
  -- Solo avisa una edición de verdad (update_expense pone updated_at). Archivar, o quitar la
  -- categoría al borrarla, también actualiza filas pero no avisa.
  if tg_op = 'UPDATE' and new.updated_at is not distinct from old.updated_at then return null; end if;
  -- Borrado en cascada al eliminar el grupo: no avisa.
  if tg_op = 'DELETE' and not exists (select 1 from public.groups where id = old.group_id) then return null; end if;
  -- Un gasto archivado que se borra no interesa.
  if tg_op = 'DELETE' and old.archived_at is not null then return null; end if;

  v_row := case when tg_op = 'DELETE' then old else new end;
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'notify_webhook_secret';
  if v_secret is null then return null; end if;

  perform net.http_post(
    url := 'https://ycnkggcelqqewdzcsyyp.supabase.co/functions/v1/notify-expense',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-webhook-secret', v_secret),
    body := jsonb_build_object(
      'op', tg_op,
      'actor', coalesce(auth.uid(), v_row.updated_by, v_row.created_by),
      'expense', jsonb_build_object(
        'id', v_row.id, 'group_id', v_row.group_id, 'description', v_row.description,
        'amount_cents', v_row.amount_cents, 'is_settlement', v_row.is_settlement, 'paid_by', v_row.paid_by
      )
    ),
    timeout_milliseconds := 30000
  );
  return null;
end $$;

-- ---------- 2. Editar: bloquea el gasto mientras se cambia ---------------

create or replace function public.update_expense(
  p_expense_id uuid,
  p_description text,
  p_amount_cents bigint,
  p_category_id uuid,
  p_paid_by uuid,
  p_splits jsonb
) returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare
  e public.expenses;
  v_sum bigint;
  s jsonb;
begin
  select * into e from public.expenses where id = p_expense_id for update;
  if not found or not public.is_member(e.group_id) then raise exception 'No eres miembro del grupo'; end if;
  if e.archived_at is not null then raise exception 'No se puede editar un gasto archivado'; end if;
  if p_amount_cents <= 0 then raise exception 'Importe no válido'; end if;
  if not exists (select 1 from public.group_members where group_id = e.group_id and user_id = p_paid_by) then
    raise exception 'El pagador no pertenece al grupo';
  end if;
  if jsonb_array_length(p_splits) = 0 then raise exception 'Elige al menos una persona'; end if;
  select coalesce(sum((x->>'share_cents')::bigint), 0) into v_sum from jsonb_array_elements(p_splits) x;
  if v_sum <> p_amount_cents then raise exception 'El reparto no suma el total'; end if;
  for s in select * from jsonb_array_elements(p_splits) loop
    if not exists (select 1 from public.group_members
                   where group_id = e.group_id and user_id = (s->>'user_id')::uuid) then
      raise exception 'Una de las personas no pertenece al grupo';
    end if;
  end loop;

  delete from public.expense_splits where expense_id = p_expense_id;
  insert into public.expense_splits (expense_id, user_id, share_cents)
  select p_expense_id, (x->>'user_id')::uuid, (x->>'share_cents')::bigint from jsonb_array_elements(p_splits) x;

  update public.expenses set
    description = trim(p_description), amount_cents = p_amount_cents, category_id = p_category_id,
    paid_by = p_paid_by, updated_at = now(), updated_by = auth.uid()
  where id = p_expense_id;
  return p_expense_id;
end $$;

-- ---------- 3. Archivar: nada cambia entre la comprobación y el archivado --

create or replace function public.archive_group_expenses(p_group_id uuid)
returns uuid language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_batch uuid;
begin
  if not public.is_member(p_group_id) then raise exception 'No eres miembro del grupo'; end if;
  -- Nadie apunta, edita ni borra gastos de este grupo hasta terminar: se archiva justo lo comprobado.
  perform 1 from public.groups where id = p_group_id for update;
  perform 1 from public.expenses where group_id = p_group_id and archived_at is null for update;
  if exists (select 1 from public.group_balances(p_group_id) where balance_cents <> 0) then
    raise exception 'Aún hay deudas pendientes en el grupo';
  end if;
  if not exists (select 1 from public.expenses where group_id = p_group_id and archived_at is null) then
    raise exception 'No hay gastos que archivar';
  end if;
  insert into public.archive_batches (group_id, archived_by) values (p_group_id, auth.uid())
  returning id into v_batch;
  update public.expenses set archived_at = now(), archive_batch_id = v_batch
  where group_id = p_group_id and archived_at is null;
  return v_batch;
end $$;

-- ---------- 4. No se sale de un grupo con saldo pendiente ----------------

create or replace function public.check_leave_settled()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  -- Sin usuario (administración) o al borrar el grupo entero no se comprueba.
  if auth.uid() is null then return old; end if;
  perform 1 from public.groups where id = old.group_id for update;
  if not found then return old; end if;
  if exists (select 1 from public.group_balances(old.group_id) b
             where b.user_id = old.user_id and b.balance_cents <> 0) then
    raise exception 'Tienes un saldo pendiente: sáldalo antes de salir';
  end if;
  return old;
end $$;
revoke execute on function public.check_leave_settled() from public, anon, authenticated;

drop trigger if exists members_leave_settled on public.group_members;
create trigger members_leave_settled before delete on public.group_members
  for each row execute function public.check_leave_settled();

-- ---------- 5. Reloj diario de recurrentes: 30 s de espera ---------------

select cron.unschedule('recurring-due') where exists (select 1 from cron.job where jobname = 'recurring-due');
select cron.schedule('recurring-due', '0 8 * * *', $cron$
  select net.http_post(
    url := 'https://ycnkggcelqqewdzcsyyp.supabase.co/functions/v1/recurring-due',
    headers := jsonb_build_object('Content-Type', 'application/json',
      'x-webhook-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'notify_webhook_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 30000
  );
$cron$);
