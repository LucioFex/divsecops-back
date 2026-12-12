#!/usr/bin/env bash
# Levanta un Postgres temporal, aplica shim + migraciones y corre los ataques. Uso: bash supabase/tests/ataques.sh
set -u
cd "$(dirname "$0")"; W=$(mktemp -d); PORT=55433
initdb -D "$W/pg" -U postgres -A trust >/dev/null && pg_ctl -D "$W/pg" -o "-p $PORT" -l "$W/pg.log" start >/dev/null && sleep 2
P="psql -X -q -p $PORT -U postgres -v ON_ERROR_STOP=1"
$P -c "create database t" && $P -d t -f shim.sql || exit 1
for f in ../migrations/*.sql; do $P -d t -f "$f" || { echo "FALLÓ $f"; pg_ctl -D "$W/pg" stop >/dev/null; exit 1; }; done
u(){ printf '00000000-0000-0000-0000-%012d' "$1"; }
for i in $(seq 1 15); do $P -d t -c "insert into auth.users(id,email,raw_user_meta_data) values ('$(u $i)','u$i@x','{\"full_name\":\"Usuario $i Prueba\"}')"; done
$P -d t -c "insert into auth.users(id,email,raw_app_meta_data) values ('$(u 99)','admin@x','{\"role\":\"admin\"}')"
$P -d t -c "update profiles set address_line='Calle Falsa 123', city='CABA', postal_code='1414' where id <> '$(u 2)'"
A="{\"sub\":\"$(u 1)\"}"; B="{\"sub\":\"$(u 2)\"}"; AD="{\"sub\":\"$(u 99)\",\"app_metadata\":{\"role\":\"admin\"}}"
q(){ psql -X -q -t -A -p $PORT -U postgres -d t -c "set role $1; set request.jwt.claims = '$2'; $3" 2>&1 | head -1; }
s(){ psql -X -q -t -A -p $PORT -U postgres -d t -c "$1" 2>&1 | head -1; }
ok(){ if echo "$2" | grep -qiE "$3"; then echo "✅ $1"; else echo "❌ $1 → $2"; FAIL=1; fi; }
FAIL=0
J=$(s "select id from products where name like 'Joystick%'"); ULT=$(s "select id from products where name like '%64 bits%'"); CRT=$(s "select id from products where name like 'Monitor%'")
ok "seed: 10 productos" "$(q anon '{}' "select count(*) from products")" '^10$'
ok "trigger crea el perfil con el nombre" "$(q authenticated "$A" "select full_name from profiles")" '^Usuario 1 Prueba$'
ok "anon cotiza" "$(q anon '{}' "select quote('[{\"product_id\":\"$J\",\"quantity\":2}]')->>'total_cents'")" '^25800000$'
ok "anon no usa cupones" "$(q anon '{}' "select quote('[{\"product_id\":\"$J\",\"quantity\":1}]','PICA10')->'coupon'->>'status'")" 'login_required'
ok "quote aplica cupón" "$(q authenticated "$A" "select quote('[{\"product_id\":\"$J\",\"quantity\":1}]','pica10')->>'total_cents'")" '^11610000$'
ok "anon no compra" "$(q anon '{}' "select checkout('[{\"product_id\":\"$J\",\"quantity\":1}]')")" 'denied|denegado'
ok "sin dirección no compra" "$(q authenticated "$B" "select checkout('[{\"product_id\":\"$J\",\"quantity\":1}]')")" 'address required'
R=$(q authenticated "$A" "select checkout('[{\"product_id\":\"$J\",\"quantity\":1,\"price_cents\":1,\"total_cents\":1}]')")
ok "precio del navegador ignorado" "$(echo "$R" | grep -o '"total_cents": [0-9]*')" '12900000'
ok "dirección copiada al pedido" "$R" 'Calle Falsa 123'
ok "cantidad negativa" "$(q authenticated "$A" "select checkout('[{\"product_id\":\"$J\",\"quantity\":-5}]')")" 'invalid cart'
ok "cantidad decimal" "$(q authenticated "$A" "select checkout('[{\"product_id\":\"$J\",\"quantity\":1.5}]')")" 'invalid cart'
ok "cantidad 11" "$(q authenticated "$A" "select checkout('[{\"product_id\":\"$J\",\"quantity\":11}]')")" 'invalid cart'
ok "producto repetido" "$(q authenticated "$A" "select checkout('[{\"product_id\":\"$J\",\"quantity\":1},{\"product_id\":\"$J\",\"quantity\":1}]')")" 'invalid cart'
ok "sin stock" "$(q authenticated "$A" "select checkout('[{\"product_id\":\"$CRT\",\"quantity\":1}]')")" 'out of stock'
q authenticated "$A" "select checkout('[{\"product_id\":\"$J\",\"quantity\":2}]')" >/dev/null
ok "una sola pending por usuario" "$(s "select count(*) from orders where user_id='$(u 1)' and status='pending'")" '^1$'
ok "la pending reemplazada devuelve stock" "$(s "select stock from products where id='$J'")" '^4$'
ok "cupón inexistente" "$(q authenticated "$A" "select checkout('[{\"product_id\":\"$J\",\"quantity\":1}]','NOEXISTE')")" 'invalid coupon'
ok "cupón aplica en checkout" "$(q authenticated "$A" "select checkout('[{\"product_id\":\"$J\",\"quantity\":1}]','PICA10')->>'discount_cents'")" '^1290000$'
OID=$(s "select id from orders where user_id='$(u 1)' and status='pending'")
s "update orders set status='paid', paid_at=now(), mp_payment_id='t1' where id='$OID'" >/dev/null
ok "cupón no se reusa después de pagar" "$(q authenticated "$A" "select checkout('[{\"product_id\":\"$J\",\"quantity\":1}]','PICA10')")" 'invalid coupon'
ok "IDOR: B no ve pedidos de A" "$(q authenticated "$B" "select count(*) from orders")" '^0$'
ok "IDOR: B no ve ítems de A" "$(q authenticated "$B" "select count(*) from order_items")" '^0$'
ok "B no inserta pedidos" "$(q authenticated "$B" "insert into orders(user_id,subtotal_cents,total_cents,ship_to,status) values ('$(u 2)',1,1,'x','paid')")" 'denied|denegado'
ok "A no se marca pagado" "$(q authenticated "$A" "update orders set status='paid'")" 'denied|denegado'
ok "B no cambia precios (sin filas)" "$(q authenticated "$B" "with x as (update products set price_cents=1 returning 1) select count(*) from x")" '^0$'
ok "user_metadata no da admin" "$(q authenticated "{\"sub\":\"$(u 2)\",\"user_metadata\":{\"role\":\"admin\"}}" "with x as (update products set price_cents=1 returning 1) select count(*) from x")" '^0$'
ok "admin edita precio" "$(q authenticated "$AD" "with x as (update products set price_cents=13900000 where id='$J' returning 1) select count(*) from x")" '^1$'
ok "audit del cambio de precio" "$(s "select count(*) from private.audit_log where action='update' and entity_id='$J'")" '^1$'
ok "admin ve todos los pedidos" "$(q authenticated "$AD" "select count(*) > 0 from orders")" '^t$'
ok "B no ve el perfil de A" "$(q authenticated "$B" "select count(*) from profiles")" '^1$'
ok "B no edita el perfil de A" "$(q authenticated "$B" "with x as (update profiles set city='hack' where id='$(u 1)' returning 1) select count(*) from x")" '^0$'
ok "B no cambia su id de perfil" "$(q authenticated "$B" "update profiles set id='$(u 1)'")" 'denied|denegado'
ok "anon no ve cupones" "$(q anon '{}' "select count(*) from coupons")" 'denied|denegado'
ok "cliente no ve cupones" "$(q authenticated "$B" "select count(*) from coupons")" 'denied|denegado'
ok "anon no ve perfiles" "$(q anon '{}' "select count(*) from profiles")" 'denied|denegado'
ok "reseña: anon no publica" "$(q anon '{}' "insert into reviews(product_id,body) values ('$J','hola')")" 'denied|denegado'
ok "reseña: no se firma por otro" "$(q authenticated "$B" "insert into reviews(product_id,body,user_id) values ('$J','x','$(u 1)')")" 'denied|denegado'
q authenticated "$B" "insert into reviews(product_id,body) values ('$J','  <script>alert(1)</script> anda bárbaro ')" >/dev/null
ok "reseña: autor lo pone la base" "$(q anon '{}' "select author_name from reviews")" '^Usuario$'
ok "reseña: una por producto" "$(q authenticated "$B" "insert into reviews(product_id,body) values ('$J','otra')")" 'already reviewed'
ok "reseña: anon no ve user_id" "$(q anon '{}' "select user_id from reviews")" 'denied|denegado'
ok "reseña: cliente no borra" "$(q authenticated "$B" "with x as (delete from reviews returning 1) select count(*) from x")" '^0$'
ok "reseña: body vacío" "$(q authenticated "$A" "insert into reviews(product_id,body) values ('$J','   ')")" 'check|viola'
ok "storage: cliente no sube" "$(q authenticated "$B" "insert into storage.objects(bucket_id,name) values ('product-images','x.png')")" 'policy|viola'
ok "storage: admin sube" "$(q authenticated "$AD" "with x as (insert into storage.objects(bucket_id,name) values ('product-images','x.png') returning 1) select count(*) from x")" '^1$'
ok "nada interno en public" "$(s "select string_agg(proname, ',') from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public'")" '^(checkout,quote|quote,checkout)$'
ok "anon no ejecuta nada de private" "$(s "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='private' and has_function_privilege('anon', p.oid, 'execute')")" '^0$'
ok "anon no ejecuta checkout" "$(s "select has_function_privilege('anon','public.checkout(jsonb,text)','execute')")" '^f$'
for i in $(seq 3 12); do (q authenticated "{\"sub\":\"$(u $i)\"}" "select checkout('[{\"product_id\":\"$ULT\",\"quantity\":1}]')" > "$W/race_$i") & done; wait
ok "carrera: la última unidad se vende una vez" "$(cat "$W"/race_* | grep -c order_id)" '^1$'
ok "carrera: stock en 0, nunca negativo" "$(s "select stock from products where id='$ULT'")" '^0$'
s "update orders set expires_at = now() - interval '1 minute' where status='pending'" >/dev/null
q authenticated "{\"sub\":\"$(u 13)\"}" "select checkout('[{\"product_id\":\"$J\",\"quantity\":1}]')" >/dev/null
ok "vencidas liberan stock" "$(s "select stock from products where id='$ULT'")" '^1$'
# Remediación: acaparamiento de stock con cuentas truchas.
CTL=$(s "select id from products where name like 'Control%'")
ok "reserva de 10 minutos" "$(s "select column_default from information_schema.columns where table_name='orders' and column_name='expires_at'")" "00:10:00"
qip(){ psql -X -q -t -A -p $PORT -U postgres -d t -c "set role authenticated; set request.jwt.claims = '{\"sub\":\"$(u $1)\"}'; set request.headers = '{\"x-forwarded-for\":\"$2, 10.0.0.1\"}'; select checkout('[{\"product_id\":\"$CTL\",\"quantity\":1}]')" 2>&1 | head -1; }
for i in 3 4 5 6 7; do qip $i 203.0.113.9 >/dev/null; done
ok "acaparamiento: la sexta reserva de la misma IP se rechaza" "$(qip 8 203.0.113.9)" 'too many reservations'
ok "acaparamiento: otra IP compra igual" "$(qip 9 198.51.100.7)" 'order_id'
ok "acaparamiento: el reemplazo propio no cuenta" "$(qip 3 203.0.113.9)" 'order_id'
ok "acaparamiento: el hash de IP no es visible" "$(q authenticated "$A" "select count(*) from private.checkout_ip")" 'denied|denegado'
ok "acaparamiento: no se guarda la IP en claro" "$(s "select count(*) from private.checkout_ip where ip_hash like '%203.0%'")" '^0$'
s "update orders set expires_at = now() - interval '1 minute' where status='pending'" >/dev/null
ok "release_expired libera vencidas sin esperar otra compra" "$(s "select private.release_expired() > 0")" '^t$'
ok "release_expired: no quedan pending vencidas" "$(s "select count(*) from orders where status='pending' and expires_at < now()")" '^0$'
ok "release_expired: stock del control repuesto" "$(s "select stock from products where id='$CTL'")" '^12$'
ok "anon no ejecuta release_expired" "$(s "select has_function_privilege('anon','private.release_expired()','execute')")" '^f$'
pg_ctl -D "$W/pg" stop >/dev/null; rm -rf "$W"
[ "$FAIL" = 0 ] && echo "TODO VERDE" || { echo "HAY ROJOS"; exit 1; }
