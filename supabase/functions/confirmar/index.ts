// Le pregunta a Mercado Pago, con nuestro token, si la orden se pagó. La URL de vuelta no decide nada.
import { createClient } from 'npm:@supabase/supabase-js@2.120.0'
import { cors, json, MP, orderId, userClient } from '../_shared/comun.ts'

type Payment = { id: number; status: string; external_reference: string; currency_id: string; transaction_amount: number }

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  if (req.method !== 'POST') return json({ error: 'method not allowed' }, 405)
  const u = await userClient(req)
  if (!u) return json({ error: 'auth required' }, 401)
  const id = await orderId(req)
  if (!id) return json({ error: 'invalid order' }, 400)

  // RLS: solo encuentra la orden si es del usuario.
  const { data: o } = await u.sb.from('orders').select('id,status,total_cents,expires_at').eq('id', id).maybeSingle()
  if (!o) return json({ error: 'not found' }, 404)
  if (o.status !== 'pending') return json({ status: o.status })

  const token = Deno.env.get('MP_ACCESS_TOKEN')
  if (!token) return json({ error: 'payments not configured' }, 503)
  const r = await fetch(`${MP}/v1/payments/search?external_reference=${o.id}&sort=date_created&criteria=desc`, {
    headers: { Authorization: `Bearer ${token}` },
  })
  if (!r.ok) return json({ error: 'payment provider error' }, 502)
  const { results = [] } = await r.json() as { results?: Payment[] }
  const ok = results.find((p) =>
    p.status === 'approved' && p.external_reference === o.id && p.currency_id === 'ARS'
    && Math.round(p.transaction_amount * 100) === Number(o.total_cents))
  if (!ok) return json({ status: 'pending' })
  if (new Date(o.expires_at) <= new Date()) {
    console.error('paid_late', o.id, ok.id)
    return json({ status: 'pending', note: 'paid_late' })
  }

  // Solo este paso usa la secret key, y solo pasa de pending a paid.
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } })
  const { data, error } = await admin.from('orders')
    .update({ status: 'paid', paid_at: new Date().toISOString(), mp_payment_id: String(ok.id) })
    .eq('id', o.id).eq('status', 'pending').select('status').maybeSingle()
  if (error) {
    console.error('mark_paid_failed', o.id, error.message)
    return json({ error: 'could not confirm' }, 500)
  }
  return json({ status: data?.status ?? 'paid' })
})
