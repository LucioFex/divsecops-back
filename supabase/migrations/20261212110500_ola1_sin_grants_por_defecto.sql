-- El proyecto todavía da grants por defecto a anon y authenticated en cada tabla nueva de public.
-- Se sacan todos y queda solo lo explícito (mismos grants que la migración del esquema).
alter default privileges for role postgres in schema public revoke all on tables from anon, authenticated;
alter default privileges for role postgres in schema public revoke all on sequences from anon, authenticated;
revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;

grant select on public.products to anon, authenticated;
grant insert (name, description, category, price_cents, stock, image_path, active),
      update (name, description, category, price_cents, stock, image_path, active)
  on public.products to authenticated;
grant select on public.profiles to authenticated;
grant update (full_name, address_line, city, postal_code) on public.profiles to authenticated;
grant select on public.orders, public.order_items to authenticated;
grant select (id, product_id, author_name, body, created_at) on public.reviews to anon, authenticated;
grant insert (product_id, body) on public.reviews to authenticated;
grant delete on public.reviews to authenticated;
