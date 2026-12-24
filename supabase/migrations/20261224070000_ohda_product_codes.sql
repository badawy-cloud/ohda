-- كود قصير فريد لكل صنف داخل النشاط: P-001, P-002, ...
-- Idempotent: آمن لإعادة التشغيل ضمن ohda-all.sql.

alter table public.products
  add column if not exists sku text;

-- تطبيع الأكواد الموجودة، وحل التكرار غير الحساس لحالة الأحرف
-- بإبقاء الأقدم وإعادة توليد الباقي.
update public.products
   set sku = upper(btrim(sku))
 where sku is not null
   and sku <> upper(btrim(sku));

with ranked as (
  select id,
         row_number() over (
           partition by business_id, upper(btrim(sku))
           order by created_at, id
         ) as rn
    from public.products
   where nullif(btrim(coalesce(sku, '')), '') is not null
)
update public.products p
   set sku = null
  from ranked r
 where p.id = r.id and r.rn > 1;

update public.products
   set sku = null
 where nullif(btrim(coalesce(sku, '')), '') is null
   and sku is not null;

-- توليد للأصناف الحالية بلا كود، مع تجنب أي P-### مستخدم.
do $$
declare
  r record;
  v_next integer;
  v_code text;
begin
  for r in
    select id, business_id
      from public.products
     where sku is null
     order by business_id, created_at, id
  loop
    perform pg_advisory_xact_lock(hashtext('ohda-product-code:' || r.business_id::text));
    select coalesce(max((substring(sku from '^P-([0-9]+)$'))::integer), 0) + 1
      into v_next
      from public.products
     where business_id = r.business_id
       and sku ~ '^P-[0-9]+$';
    loop
      v_code := 'P-' || lpad(v_next::text, 3, '0');
      exit when not exists (
        select 1 from public.products
         where business_id = r.business_id
           and upper(sku) = v_code
      );
      v_next := v_next + 1;
    end loop;
    update public.products set sku = v_code where id = r.id;
  end loop;
end;
$$;

create unique index if not exists uq_products_business_sku_ci
  on public.products (business_id, upper(btrim(sku)))
  where sku is not null;

create or replace function public.ohda_assign_product_code()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_next integer;
  v_code text;
begin
  new.sku := nullif(upper(btrim(coalesce(new.sku, ''))), '');
  if new.sku is not null then
    return new;
  end if;

  perform pg_advisory_xact_lock(
    hashtext('ohda-product-code:' || new.business_id::text));

  select coalesce(max((substring(sku from '^P-([0-9]+)$'))::integer), 0) + 1
    into v_next
    from public.products
   where business_id = new.business_id
     and sku ~ '^P-[0-9]+$';

  loop
    v_code := 'P-' || lpad(v_next::text, 3, '0');
    exit when not exists (
      select 1 from public.products
       where business_id = new.business_id
         and upper(sku) = v_code
    );
    v_next := v_next + 1;
  end loop;

  new.sku := v_code;
  return new;
end;
$$;

drop trigger if exists ohda_assign_product_code on public.products;
create trigger ohda_assign_product_code
  before insert or update of sku, business_id on public.products
  for each row execute function public.ohda_assign_product_code();

comment on column public.products.sku is
  'Short unique product code within the business, e.g. P-001. Auto-generated when empty.';
