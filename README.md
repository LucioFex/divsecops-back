# diVSecOps: back

Back de la app de la Picanthon Cyberseguridad (sábado 2026-12-12). Vacío a propósito: se construye durante el evento.

Plan: Supabase. Migraciones SQL en `supabase/migrations/`, edge functions en `supabase/functions/`. El esquema, las políticas RLS y la función `checkout()` salen de las recetas verificadas en el repo del cerebro (`LucioFex/divSecOps`, `wiki/tienda/tienda-recetas-supabase.md`), adaptadas a la consigna.

## Lo que ya está prendido
- `.github/workflows/seguridad.yml`: gitleaks y Semgrep en cada push. Actions fijadas por SHA. Dependabot para las Actions, con 7 días de espera antes de proponer una versión nueva.

## Reglas del repo
- RLS en todas las tablas desde el primer `create table`.
- La lógica de plata (precio, stock, cupón, total) vive en funciones de Postgres, nunca en el cliente.
- Rol admin en `app_metadata`.
- Sin SQL dinámico. Si no queda otra, `format('%I')` para identificadores y parámetros para valores.
- Ningún secreto en el repo: las claves van como secretos de Supabase o de Vercel.
