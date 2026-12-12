import { createClient, type SupabaseClient } from 'npm:@supabase/supabase-js@2.120.0'

const ORIGIN = 'https://luciofex.github.io'
export const cors = {
  'Access-Control-Allow-Origin': ORIGIN,
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Vary': 'Origin',
}
export const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, 'content-type': 'application/json' } })

export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
export const MP = 'https://api.mercadopago.com'

// Cliente con el JWT del usuario: RLS decide qué órdenes ve. Nunca se recibe un user_id.
export async function userClient(req: Request): Promise<{ sb: SupabaseClient; email: string } | null> {
  const auth = req.headers.get('Authorization') ?? ''
  if (!auth.startsWith('Bearer ')) return null
  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_ANON_KEY')!, {
    global: { headers: { Authorization: auth } },
    auth: { persistSession: false },
  })
  const { data, error } = await sb.auth.getUser(auth.slice(7))
  if (error || !data.user) return null
  return { sb, email: data.user.email ?? '' }
}

export async function orderId(req: Request): Promise<string | null> {
  const body = await req.json().catch(() => null)
  const id = body?.order_id
  return typeof id === 'string' && UUID.test(id) ? id : null
}
