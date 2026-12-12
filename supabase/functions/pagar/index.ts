// Arma la preferencia de Mercado Pago con el total de la base. El navegador solo manda el id de su orden.
import { cors, json, MP, orderId, userClient } from '../_shared/comun.ts'

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  if (req.method !== 'POST') return json({ error: 'method not allowed' }, 405)
  const u = await userClient(req)
  if (!u) return json({ error: 'auth required' }, 401)
  const id = await orderId(req)
  if (!id) return json({ error: 'invalid order' }, 400)

  const { data: o } = await u.sb.from('orders').select('id,status,total_cents,expires_at').eq('id', id).maybeSingle()
  if (!o || o.status !== 'pending' || new Date(o.expires_at) <= new Date()) return json({ error: 'order not payable' }, 409)

  const token = Deno.env.get('MP_ACCESS_TOKEN')
  const site = Deno.env.get('SITE_URL')
  if (!token || !site) return json({ error: 'payments not configured' }, 503)
  const back = `${site}?pedido=${o.id}`
  const r = await fetch(`${MP}/checkout/preferences`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${token}`, 'content-type': 'application/json', 'X-Idempotency-Key': `pref-${o.id}` },
    body: JSON.stringify({
      items: [{ id: o.id, title: `Pedido Ficha #${o.id.slice(0, 8)}`, quantity: 1, unit_price: Number(o.total_cents) / 100, currency_id: 'ARS' }],
      external_reference: o.id,
      back_urls: { success: back, pending: back, failure: back },
      auto_return: 'approved',
      expires: true,
      expiration_date_to: o.expires_at,
      payment_methods: { excluded_payment_types: [{ id: 'ticket' }, { id: 'atm' }] },
    }),
  })
  if (!r.ok) {
    console.error('mp_preference_failed', r.status, await r.text())
    return json({ error: 'payment provider error' }, 502)
  }
  const pref = await r.json()
  return json({ init_point: pref.sandbox_init_point ?? pref.init_point })
})
