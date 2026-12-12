-- Ola 1 de la tienda Ficha: esquema, RLS, grants y funciones de plata.
-- Diseño: cerebro del equipo, wiki/tienda/tienda-arquitectura.md (v2).
-- Regla: lo que no tiene grant explícito, la API no lo ve. Lo interno vive en el schema private (no expuesto).

create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated;

alter default privileges in schema public revoke execute on functions from public;
alter default privileges in schema private revoke execute on functions from public;
alter default privileges for role postgres in schema public revoke execute on functions from anon, authenticated;
alter default privileges for role postgres in schema private revoke execute on functions from anon, authenticated;

-- ---------- Tablas ----------

create table public.products (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 120),
  description text not null default '' check (char_length(description) <= 2000),
  category text not null check (category in ('consolas','portatiles','arcade','controles','accesorios')),
  price_cents integer not null check (price_cents between 1 and 99999999),
  stock integer not null default 0 check (stock between 0 and 100000),
  image_path text check (image_path ~ '^[a-z0-9-]{1,64}\.(png|jpg|jpeg|webp)$'),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '' check (char_length(full_name) <= 80),
  address_line text not null default '' check (char_length(address_line) <= 160),
  city text not null default '' check (char_length(city) <= 80),
  postal_code text not null default '' check (postal_code ~ '^[A-Za-z0-9 ]{0,10}$'),
  updated_at timestamptz not null default now()
);

create table public.coupons (
  code text primary key check (code ~ '^[A-Z0-9]{3,20}$'),
  percent_off integer not null check (percent_off between 1 and 50),
  max_uses integer not null check (max_uses > 0),
  expires_at timestamptz not null
);

create table public.orders (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id),
  status text not null default 'pending' check (status in ('pending','paid','cancelled')),
  subtotal_cents bigint not null check (subtotal_cents > 0),
  discount_cents bigint not null default 0 check (discount_cents >= 0),
  total_cents bigint not null check (total_cents > 0),
  coupon_code text references public.coupons(code),
  ship_to text not null check (char_length(ship_to) between 1 and 300),
  mp_payment_id text unique,
  expires_at timestamptz not null default now() + interval '15 minutes',
  paid_at timestamptz,
  created_at timestamptz not null default now(),
  check (total_cents = subtotal_cents - discount_cents),
  check (status <> 'paid' or (paid_at is not null and mp_payment_id is not null))
);
-- Una sola orden pending por usuario, y un cupón una vez por usuario (vuelve a estar libre si la orden se cancela).
create unique index orders_one_pending_per_user on public.orders (user_id) where status = 'pending';
create unique index orders_coupon_once_per_user on public.orders (user_id, coupon_code)
  where coupon_code is not null and status in ('pending','paid');
create index orders_user_created on public.orders (user_id, created_at desc);
create index orders_pending_expiry on public.orders (expires_at) where status = 'pending';

create table public.order_items (
  order_id uuid not null references public.orders(id) on delete cascade,
  product_id uuid not null references public.products(id),
  name text not null,
  unit_price_cents integer not null check (unit_price_cents > 0),
  quantity integer not null check (quantity between 1 and 10),
  primary key (order_id, product_id)
);
create index order_items_product on public.order_items (product_id);

create table public.reviews (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id),
  user_id uuid not null references auth.users(id) on delete cascade,
  author_name text not null check (char_length(author_name) between 1 and 40),
  body text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now(),
  unique (product_id, user_id)
);
create index reviews_product on public.reviews (product_id, created_at desc);
create index reviews_user on public.reviews (user_id);

create table private.audit_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  actor uuid,
  action text not null,
  entity text,
  entity_id text,
  detail jsonb not null default '{}'
);

alter table public.products    enable row level security;
alter table public.profiles    enable row level security;
alter table public.coupons     enable row level security;
alter table public.orders      enable row level security;
alter table public.order_items enable row level security;
alter table public.reviews     enable row level security;
alter table private.audit_log  enable row level security;

-- ---------- Funciones internas ----------

-- El rol sale de app_metadata, que el usuario no puede editar. (Ola 2: exigir aal2.)
create function private.is_admin() returns boolean
language sql stable set search_path = '' as $$
  select coalesce((auth.jwt() -> 'app_metadata' ->> 'role') = 'admin', false)
$$;

-- Rechazo con rastro: el log sobrevive al rollback, el audit_log no.
create function private.fail(msg text, ctx jsonb default '{}', det text default null) returns void
language plpgsql set search_path = '' as $$
begin
  raise log 'tienda_rechazo msg=% uid=% ctx=%', msg, auth.uid(), left(ctx::text, 500);
  raise exception using errcode = 'P0001', message = msg, detail = coalesce(det, '');
end $$;

-- Valida el carrito que manda el navegador: solo ids y cantidades enteras de 1 a 10, sin repetidos.
create function private.cart(items jsonb) returns table(pid uuid, qty integer, ord integer)
language plpgsql stable set search_path = '' as $$
begin
  if items is null or jsonb_typeof(items) <> 'array' or jsonb_array_length(items) not between 1 and 10 then
    perform private.fail('invalid cart', jsonb_build_object('reason', 'shape'));
  end if;
  if exists (
    select 1 from jsonb_array_elements(items) e
    where jsonb_typeof(e) <> 'object'
       or coalesce(e ->> 'product_id', '') !~ '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$'
       or jsonb_typeof(e -> 'quantity') is distinct from 'number'
       or (case when (e ->> 'quantity') ~ '^[0-9]{1,2}$' then (e ->> 'quantity')::int else 0 end) not between 1 and 10
  ) then
    perform private.fail('invalid cart', jsonb_build_object('reason', 'item'));
  end if;
  if (select count(distinct lower(e ->> 'product_id')) from jsonb_array_elements(items) e) <> jsonb_array_length(items) then
    perform private.fail('invalid cart', jsonb_build_object('reason', 'duplicate'));
  end if;
  return query
    select (t.e ->> 'product_id')::uuid, (t.e ->> 'quantity')::int, t.o::int
    from jsonb_array_elements(items) with ordinality as t(e, o);
end $$;

-- Cancela una orden pending y devuelve el stock. El cupón queda libre solo (índice parcial).
create function private.cancel_order(p_order uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.orders set status = 'cancelled' where id = p_order and status = 'pending';
  if found then
    perform 1 from public.products p
      where p.id in (select i.product_id from public.order_items i where i.order_id = p_order)
      order by p.id for update;
    update public.products p set stock = p.stock + i.quantity
      from public.order_items i where i.order_id = p_order and p.id = i.product_id;
    insert into private.audit_log (actor, action, entity, entity_id, detail)
      values (auth.uid(), 'order_cancelled', 'order', p_order::text, jsonb_build_object('reason', p_reason));
  end if;
end $$;

-- Descuento de un cupón para este usuario, o null si no vale. Mismo resultado para inexistente, vencido o agotado.
create function private.coupon_percent(p_code text, p_user uuid) returns integer
language sql stable set search_path = '' as $$
  select c.percent_off from public.coupons c
  where c.code = p_code and c.expires_at > now()
    and (select count(*) from public.orders o
         where o.coupon_code = c.code
           and (o.status = 'paid' or (o.status = 'pending' and o.expires_at > now() and o.user_id <> p_user))) < c.max_uses
    and not exists (select 1 from public.orders o
                    where o.user_id = p_user and o.coupon_code = c.code and o.status = 'paid')
$$;

-- ---------- API: cotizar y comprar ----------

-- Cotiza el carrito con los precios de la base. Sin efectos. Anon cotiza sin cupón.
create function public.quote(items jsonb, coupon text default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_code text := nullif(upper(btrim(coupon)), '');
  v_lines jsonb;
  v_sub bigint;
  v_pct integer;
  v_status text := 'none';
  v_disc bigint := 0;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
           'product_id', c.pid,
           'name', p.name,
           'unit_price_cents', p.price_cents,
           'quantity', c.qty,
           'stock', p.stock,
           'available', p.id is not null and p.stock >= c.qty,
           'line_cents', coalesce(p.price_cents::bigint * c.qty, 0)) order by c.ord), '[]'::jsonb),
         coalesce(sum(p.price_cents::bigint * c.qty) filter (where p.stock >= c.qty), 0)
    into v_lines, v_sub
  from private.cart(items) c
  left join public.products p on p.id = c.pid and p.active;

  if v_code is not null then
    if v_user is null then
      v_status := 'login_required';
    else
      v_pct := private.coupon_percent(v_code, v_user);
      if v_pct is null then v_status := 'invalid';
      else v_status := 'applied'; v_disc := v_sub * v_pct / 100;
      end if;
    end if;
  end if;

  return jsonb_build_object(
    'lines', v_lines,
    'subtotal_cents', v_sub,
    'discount_cents', v_disc,
    'total_cents', v_sub - v_disc,
    'coupon', jsonb_build_object('code', v_code, 'status', v_status, 'percent_off', coalesce(v_pct, 0)));
end $$;

-- Crea la orden pending con precios, stock y cupón de la base. Nunca recibe user_id ni precios.
create function public.checkout(items jsonb, coupon text default null) returns jsonb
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

-- ---------- Triggers ----------

create function private.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, full_name)
  values (new.id, left(btrim(coalesce(new.raw_user_meta_data ->> 'full_name', '')), 80))
  on conflict (id) do nothing;
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function private.handle_new_user();

create function private.touch_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;
create trigger products_touch before update on public.products for each row execute function private.touch_updated_at();
create trigger profiles_touch before update on public.profiles for each row execute function private.touch_updated_at();

-- La reseña la firma la base: user_id y autor nunca vienen del navegador.
create function private.reviews_before_insert() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_name text;
begin
  new.id := gen_random_uuid();
  new.created_at := now();
  new.user_id := auth.uid();
  new.body := btrim(coalesce(new.body, ''));
  if new.user_id is null then perform private.fail('auth required'); end if;
  if not exists (select 1 from public.products p where p.id = new.product_id and p.active) then
    perform private.fail('product unavailable');
  end if;
  if exists (select 1 from public.reviews r where r.product_id = new.product_id and r.user_id = new.user_id) then
    perform private.fail('already reviewed');
  end if;
  select nullif(split_part(btrim(p.full_name), ' ', 1), '') into v_name from public.profiles p where p.id = new.user_id;
  new.author_name := left(coalesce(v_name, 'Cliente'), 40);
  return new;
end $$;
create trigger reviews_before_insert before insert on public.reviews
  for each row execute function private.reviews_before_insert();

-- Audit de cambios de precio, visibilidad y altas de productos.
create function private.audit_products() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into private.audit_log (actor, action, entity, entity_id, detail)
  values (auth.uid(), lower(tg_op), 'product', new.id::text,
          jsonb_build_object('old_price', case when tg_op = 'UPDATE' then old.price_cents end, 'new_price', new.price_cents,
                             'old_active', case when tg_op = 'UPDATE' then old.active end, 'new_active', new.active));
  return new;
end $$;
create trigger products_audit_insert after insert on public.products
  for each row execute function private.audit_products();
create trigger products_audit_update after update on public.products
  for each row when (old.price_cents is distinct from new.price_cents or old.active is distinct from new.active)
  execute function private.audit_products();

-- ---------- Permisos de funciones ----------

revoke execute on all functions in schema private from public, anon, authenticated;
grant execute on function private.is_admin() to authenticated;

revoke execute on function public.quote(jsonb, text) from public;
revoke execute on function public.checkout(jsonb, text) from public, anon;
grant execute on function public.quote(jsonb, text) to anon, authenticated;
grant execute on function public.checkout(jsonb, text) to authenticated;

-- ---------- RLS y grants ----------

-- products: todos leen los activos, el admin ve todo y edita. Borrar es archivar (active = false).
create policy products_select_anon on public.products for select to anon using (active);
create policy products_select_auth on public.products for select to authenticated
  using (active or (select private.is_admin()));
create policy products_insert_admin on public.products for insert to authenticated
  with check ((select private.is_admin()));
create policy products_update_admin on public.products for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
grant select on public.products to anon, authenticated;
grant insert (name, description, category, price_cents, stock, image_path, active),
      update (name, description, category, price_cents, stock, image_path, active)
  on public.products to authenticated;

-- profiles: cada uno la suya. Solo nombre y dirección se editan.
create policy profiles_select_own on public.profiles for select to authenticated
  using (id = (select auth.uid()));
create policy profiles_update_own on public.profiles for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));
grant select on public.profiles to authenticated;
grant update (full_name, address_line, city, postal_code) on public.profiles to authenticated;

-- orders y order_items: cada uno los suyos, el admin todos. Nadie escribe directo: solo checkout().
create policy orders_select on public.orders for select to authenticated
  using (user_id = (select auth.uid()) or (select private.is_admin()));
create policy order_items_select on public.order_items for select to authenticated
  using (exists (select 1 from public.orders o
                 where o.id = order_id and (o.user_id = (select auth.uid()) or (select private.is_admin()))));
grant select on public.orders, public.order_items to authenticated;

-- reviews: lectura pública sin user_id. Publica el logueado, borra el admin.
create policy reviews_select on public.reviews for select to anon, authenticated using (true);
create policy reviews_insert on public.reviews for insert to authenticated
  with check (user_id = (select auth.uid()));
create policy reviews_delete_admin on public.reviews for delete to authenticated
  using ((select private.is_admin()));
grant select (id, product_id, author_name, body, created_at) on public.reviews to anon, authenticated;
grant insert (product_id, body) on public.reviews to authenticated;
grant delete on public.reviews to authenticated;

-- coupons y private.*: sin grants ni políticas. No existen para la API.

-- ---------- Storage: imágenes de productos ----------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('product-images', 'product-images', true, 2097152, array['image/png','image/jpeg','image/webp'])
on conflict (id) do update
  set public = excluded.public, file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

create policy product_images_admin_select on storage.objects for select to authenticated
  using (bucket_id = 'product-images' and (select private.is_admin()));
create policy product_images_admin_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'product-images' and (select private.is_admin()));
create policy product_images_admin_update on storage.objects for update to authenticated
  using (bucket_id = 'product-images' and (select private.is_admin()))
  with check (bucket_id = 'product-images' and (select private.is_admin()));
create policy product_images_admin_delete on storage.objects for delete to authenticated
  using (bucket_id = 'product-images' and (select private.is_admin()));
