-- Remediación (2026-12-12): acaparamiento de stock con cuentas truchas.
-- A las 13:48 el escáner creó 22 cuentas y cada una reservó 1 unidad: auriculares a 0 y el stock
-- volvía recién con la próxima compra. Tres cambios:
-- 1. La reserva dura 10 minutos en vez de 15.
-- 2. pg_cron libera las reservas vencidas cada minuto (antes solo las liberaba un checkout nuevo).
-- 3. Como mucho 5 reservas vivas por IP. La IP se guarda como hash en private, nunca expuesta.

alter table public.orders alter column expires_at set default now() + interval '10 minutes';

create table private.checkout_ip (
  order_id uuid primary key references public.orders (id) on delete cascade,
  ip_hash text not null,
  created_at timestamptz not null default now()
);
create index checkout_ip_hash on private.checkout_ip (ip_hash);
revoke all on private.checkout_ip from public, anon, authenticated;

-- IP del cliente según el gateway (primer valor de x-forwarded-for), como hash. Null fuera de la API.
create function private.client_ip_hash() returns text
language sql stable set search_path = '' as $$
  select md5('ficha:' || nullif(btrim(split_part(
    coalesce(nullif(current_setting('request.headers', true), ''), '{}')::json ->> 'x-forwarded-for', ',', 1)), ''))
$$;

-- Cancela las pending vencidas y devuelve su stock. La corre pg_cron cada minuto.
create function private.release_expired() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  r record;
  n integer := 0;
begin
  for r in
    select o.id from public.orders o
    where o.status = 'pending' and o.expires_at < now()
    order by o.created_at limit 500
    for update skip locked
  loop
    perform private.cancel_order(r.id, 'expired');
    n := n + 1;
  end loop;
  return n;
end $$;

create or replace function public.checkout(items jsonb, coupon text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_code text := nullif(upper(btrim(coupon)), '');
  v_pct integer := 0;
  v_lines jsonb := '[]'::jsonb;
  v_sub bigint := 0;
  v_disc bigint;
  v_ship text;
  v_order uuid;
  v_exp timestamptz;
  v_name text;
  v_price integer;
  v_stock integer;
  v_ip text := private.client_ip_hash();
  v_live integer;
  r record;
begin
  if v_user is null then perform private.fail('auth required'); end if;
  -- Un checkout a la vez por usuario.
  perform pg_advisory_xact_lock(hashtextextended('checkout:' || v_user::text, 0));

  -- La pending propia se reemplaza, y las vencidas de cualquiera liberan stock y cupón.
  for r in
    select o.id, (o.user_id = v_user) as own from public.orders o
    where o.status = 'pending' and (o.user_id = v_user or o.expires_at < now())
    order by o.created_at limit 50
    for update skip locked
  loop
    perform private.cancel_order(r.id, case when r.own then 'replaced' else 'expired' end);
  end loop;

  -- Acaparamiento con cuentas truchas: como mucho 5 reservas vivas por IP. Sin IP (llamada interna) no aplica.
  if v_ip is not null then
    perform pg_advisory_xact_lock(hashtextextended('checkout-ip:' || v_ip, 0));
    select count(*) into v_live from private.checkout_ip c
      join public.orders o on o.id = c.order_id
      where c.ip_hash = v_ip and o.status = 'pending' and o.expires_at > now();
    if v_live >= 5 then
      perform private.fail('too many reservations', jsonb_build_object('live', v_live));
    end if;
  end if;

  select nullif(concat_ws(', ', nullif(btrim(p.address_line), ''), nullif(btrim(p.city), ''), nullif(btrim(p.postal_code), '')), '')
    into v_ship from public.profiles p where p.id = v_user;
  if v_ship is null or not exists (select 1 from public.profiles p where p.id = v_user and btrim(p.address_line) <> '') then
    perform private.fail('address required');
  end if;

  -- Productos en orden de id: dos compras simultáneas no se trancan entre sí.
  for r in select c.pid, c.qty from private.cart(items) c order by c.pid loop
    select p.name, p.price_cents, p.stock into v_name, v_price, v_stock
      from public.products p where p.id = r.pid and p.active for update;
    if not found then
      perform private.fail('product unavailable', jsonb_build_object('product_id', r.pid), r.pid::text);
    end if;
    if v_stock < r.qty then
      perform private.fail('out of stock', jsonb_build_object('product_id', r.pid), r.pid::text);
    end if;
    update public.products set stock = stock - r.qty where id = r.pid;
    v_lines := v_lines || jsonb_build_object('product_id', r.pid, 'name', v_name, 'unit_price_cents', v_price, 'quantity', r.qty);
    v_sub := v_sub + v_price::bigint * r.qty;
  end loop;

  if v_code is not null then
    perform 1 from public.coupons c where c.code = v_code for update;
    v_pct := private.coupon_percent(v_code, v_user);
    if v_pct is null then
      perform private.fail('invalid coupon', jsonb_build_object('code', left(v_code, 20)));
    end if;
  end if;

  v_disc := v_sub * v_pct / 100;
  insert into public.orders (user_id, subtotal_cents, discount_cents, total_cents, coupon_code, ship_to)
    values (v_user, v_sub, v_disc, v_sub - v_disc, v_code, v_ship)
    returning id, expires_at into v_order, v_exp;
  if v_ip is not null then
    insert into private.checkout_ip (order_id, ip_hash) values (v_order, v_ip);
  end if;
  insert into public.order_items (order_id, product_id, name, unit_price_cents, quantity)
    select v_order, (l ->> 'product_id')::uuid, l ->> 'name', (l ->> 'unit_price_cents')::int, (l ->> 'quantity')::int
    from jsonb_array_elements(v_lines) l;
  insert into private.audit_log (actor, action, entity, entity_id, detail)
    values (v_user, 'checkout', 'order', v_order::text,
            jsonb_build_object('total_cents', v_sub - v_disc, 'coupon', v_code, 'lines', v_lines));

  return jsonb_build_object(
    'order_id', v_order, 'subtotal_cents', v_sub, 'discount_cents', v_disc,
    'total_cents', v_sub - v_disc, 'expires_at', v_exp, 'ship_to', v_ship);
end $$;

revoke execute on function private.client_ip_hash() from public, anon, authenticated;
revoke execute on function private.release_expired() from public, anon, authenticated;

-- pg_cron existe en Supabase. En el Postgres local de los tests puede no estar: ahí se saltea.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    perform cron.schedule('liberar-reservas-vencidas', '* * * * *', 'select private.release_expired()');
  end if;
end $$;
