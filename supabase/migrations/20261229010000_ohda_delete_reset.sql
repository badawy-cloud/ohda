-- حذف العملاء وتصفير السوبر أدمن (طلب يوسف 2026-12-29)
-- المدير: مسح كل عملاء نشاطه. المندوب: عميل عميل (بتوعه بس).
-- السوبر: تصفير كل قسم بزر لوحده، مفيش زر كله مع بعضه.

-- السماح للحذف المقصود بتجاوز حراس السجلات الثابتة داخل RPC بس.
create or replace function public.guard_field_immutable()
returns trigger language plpgsql set search_path = '' as $$
begin
  if coalesce(current_setting('ohda.reset', true), '') = '1' then
    return old;
  end if;
  raise exception '% سجل ثابت لا يُعدّل ولا يُحذف', tg_table_name
    using errcode = '42501', hint = 'field_record_immutable';
end;
$$;

create or replace function public.guard_order_item_change()
returns trigger language plpgsql set search_path = '' as $$
begin
  if coalesce(current_setting('ohda.reset', true), '') = '1' then
    return old;
  end if;
  if tg_op = 'DELETE' then
    raise exception 'أصناف الطلب سجل ثابت لا يُحذف، التعديل بيعلّمها superseded'
      using errcode = '42501', hint = 'field_record_immutable';
  end if;
  if coalesce(current_setting('ohda.order_edit', true), '') = '1'
     and old.superseded_at is null
     and new.superseded_at is not null
     and new.superseded_by_revision is not null
     and new.id = old.id and new.order_id = old.order_id
     and new.product_id = old.product_id
     and new.unit_id is not distinct from old.unit_id
     and new.unit_kind is not distinct from old.unit_kind
     and new.unit_name = old.unit_name
     and new.quantity_units = old.quantity_units
     and new.conversion_to_base is not distinct from old.conversion_to_base
     and new.pieces_per_carton is not distinct from old.pieces_per_carton
     and new.dozens_per_carton is not distinct from old.dozens_per_carton
     and new.base_quantity_pieces = old.base_quantity_pieces
     and new.unit_price_piasters = old.unit_price_piasters
     and new.total_piasters = old.total_piasters
     and new.revision_number = old.revision_number
     and new.created_at = old.created_at then
    return new;
  end if;
  raise exception 'أصناف الطلب لا تُعدّل مباشرة، التعديل من edit_customer_order بس'
    using errcode = '42501', hint = 'order_edit_rpc_only';
end;
$$;

create or replace function public.is_business_manager(p_business_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.business_members bm
    where bm.business_id = p_business_id and bm.user_id = auth.uid()
      and bm.role = 'supplier' and bm.active
  );
$$;

-- مسح عميل واحد وكل سجلاته. المندوب بتوعه بس، المدير/السوبر أي عميل في النشاط.
create or replace function public.delete_customer(p_business_id uuid, p_customer_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_assigned uuid;
begin
  select assigned_rep_id into v_assigned from public.customers
   where business_id = p_business_id and id = p_customer_id;
  if not found then raise exception 'العميل مش موجود'; end if;
  if not (public.is_super_admin() or public.is_business_manager(p_business_id)
          or (public.is_rep(p_business_id) and v_assigned = auth.uid())) then
    raise exception 'مفيش صلاحية تمسح العميل ده' using errcode = '42501';
  end if;
  perform set_config('ohda.reset', '1', true);
  delete from public.customer_ledger where business_id = p_business_id and customer_id = p_customer_id;
  delete from public.order_items where order_id in (select id from public.orders where business_id = p_business_id and customer_id = p_customer_id);
  delete from public.order_revisions where order_id in (select id from public.orders where business_id = p_business_id and customer_id = p_customer_id);
  delete from public.orders where business_id = p_business_id and customer_id = p_customer_id;
  delete from public.delivery_order_items where delivery_order_id in (select id from public.delivery_orders where business_id = p_business_id and customer_id = p_customer_id);
  delete from public.delivery_orders where business_id = p_business_id and customer_id = p_customer_id;
  delete from public.invoices where business_id = p_business_id and customer_id = p_customer_id;
  delete from public.route_visits where business_id = p_business_id and customer_id = p_customer_id;
  delete from public.customers where business_id = p_business_id and id = p_customer_id;
  return jsonb_build_object('deleted', 1);
end;
$$;

-- المدير بس: مسح كل عملاء نشاطه مع بعض.
create or replace function public.manager_delete_all_customers(p_business_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_count int;
begin
  if not public.is_business_manager(p_business_id) then
    raise exception 'مسح كل العملاء للمدير بس' using errcode = '42501';
  end if;
  select count(*) into v_count from public.customers where business_id = p_business_id;
  perform set_config('ohda.reset', '1', true);
  delete from public.customer_ledger where business_id = p_business_id;
  delete from public.order_items where order_id in (select id from public.orders where business_id = p_business_id);
  delete from public.order_revisions where order_id in (select id from public.orders where business_id = p_business_id);
  delete from public.orders where business_id = p_business_id;
  delete from public.delivery_order_items where delivery_order_id in (select id from public.delivery_orders where business_id = p_business_id);
  delete from public.delivery_orders where business_id = p_business_id;
  delete from public.invoices where business_id = p_business_id;
  delete from public.route_visits where business_id = p_business_id;
  delete from public.customers where business_id = p_business_id;
  return jsonb_build_object('deleted', v_count);
end;
$$;

-- السوبر بس: تصفير قسم واحد كل مرة.
create or replace function public.super_reset_category(p_business_id uuid, p_category text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_count int := 0;
begin
  if not public.is_super_admin() then
    raise exception 'التصفير للسوبر أدمن بس' using errcode = '42501';
  end if;
  perform set_config('ohda.reset', '1', true);
  if p_category = 'customers' then
    select count(*) into v_count from public.customers where business_id = p_business_id;
    delete from public.customer_ledger where business_id = p_business_id;
    delete from public.order_items where order_id in (select id from public.orders where business_id = p_business_id);
    delete from public.order_revisions where order_id in (select id from public.orders where business_id = p_business_id);
    delete from public.orders where business_id = p_business_id;
    delete from public.delivery_order_items where delivery_order_id in (select id from public.delivery_orders where business_id = p_business_id);
    delete from public.delivery_orders where business_id = p_business_id;
    delete from public.invoices where business_id = p_business_id;
    delete from public.route_visits where business_id = p_business_id;
    delete from public.customers where business_id = p_business_id;
  elsif p_category = 'records' then
    select count(*) into v_count from public.orders where business_id = p_business_id;
    delete from public.order_items where order_id in (select id from public.orders where business_id = p_business_id);
    delete from public.order_revisions where order_id in (select id from public.orders where business_id = p_business_id);
    delete from public.orders where business_id = p_business_id;
    delete from public.delivery_order_items where delivery_order_id in (select id from public.delivery_orders where business_id = p_business_id);
    delete from public.delivery_orders where business_id = p_business_id;
    delete from public.invoices where business_id = p_business_id;
    delete from public.route_visits where business_id = p_business_id;
    delete from public.day_closings where business_id = p_business_id;
    delete from public.movements where business_id = p_business_id;
  elsif p_category = 'custody' then
    select count(*) into v_count from public.loads where business_id = p_business_id;
    delete from public.load_items where load_id in (select id from public.loads where business_id = p_business_id);
    delete from public.loads where business_id = p_business_id;
    delete from public.stock_alerts where business_id = p_business_id;
  elsif p_category = 'debts' then
    select count(*) into v_count from public.customer_ledger where business_id = p_business_id;
    delete from public.customer_ledger where business_id = p_business_id;
    update public.customers set current_debt_piasters = 0, opening_balance_piasters = 0
     where business_id = p_business_id;
  elsif p_category = 'expenses' then
    select count(*) into v_count from public.expenses where business_id = p_business_id;
    delete from public.expenses where business_id = p_business_id;
  else
    raise exception 'قسم تصفير مش معروف: %', p_category;
  end if;
  return jsonb_build_object('category', p_category, 'deleted', v_count);
end;
$$;

revoke all on function public.delete_customer(uuid, uuid) from public, anon;
revoke all on function public.manager_delete_all_customers(uuid) from public, anon;
revoke all on function public.super_reset_category(uuid, text) from public, anon;
grant execute on function public.delete_customer(uuid, uuid) to authenticated;
grant execute on function public.manager_delete_all_customers(uuid) to authenticated;
grant execute on function public.super_reset_category(uuid, text) to authenticated;
