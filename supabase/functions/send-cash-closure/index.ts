// send-cash-closure — manda por correo (Resend) el PDF de un cierre de caja.
//
// La app genera el PDF (el mismo de "Imprimir 80mm") y lo manda aquí con el
// id de la sesión. Esta función:
//   1. Verifica al usuario y que pueda ver esa sesión (RLS de cash_sessions).
//   2. Exige la sesión CERRADA: con la caja abierta el cuadre es a ciegas.
//   3. Toma los destinatarios de `app_settings.cash_closure_emails` de la
//      empresa de la sucursal (migración 116). Nunca del cuerpo de la
//      petición: así no sirve para mandarle correo a cualquiera.
//   4. Envía con Resend: RESEND_API_KEY y RESEND_FROM en el entorno de
//      edge functions (p. ej. RESEND_FROM="Busi Pos <no-reply@busiposweb.com>").
//
// Respuesta: { sent_to: string[] } o { error, code }.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

import {
  base64Bytes,
  closureFilename,
  closureHtml,
  closureSubject,
  looksLikePdf,
  MAX_PDF_BYTES,
  parseRecipients,
} from '../_shared/cash-closure-email.ts'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

function json(status: number, body: Record<string, unknown>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  })
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }
  if (req.method !== 'POST') {
    return json(405, { error: 'Método no permitido.', code: 'method_not_allowed' })
  }

  const resendKey = Deno.env.get('RESEND_API_KEY')
  const resendFrom = Deno.env.get('RESEND_FROM')
  if (!resendKey || !resendFrom) {
    return json(503, {
      error: 'El envío de correos no está configurado en el servidor.',
      code: 'not_configured',
    })
  }

  try {
    const authorization = req.headers.get('Authorization')
    if (!authorization) return json(401, { error: 'No autenticado.', code: 'unauthorized' })

    const callerClient = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_ANON_KEY')!,
      {
        global: { headers: { Authorization: authorization } },
        auth: { autoRefreshToken: false, persistSession: false },
      },
    )
    const adminClient = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
      { auth: { autoRefreshToken: false, persistSession: false } },
    )

    const { data: { user }, error: authError } = await callerClient.auth.getUser()
    if (authError || !user) return json(401, { error: 'No autenticado.', code: 'unauthorized' })

    const body = await req.json().catch(() => null)
    const sessionId = typeof body?.cash_session_id === 'string' ? body.cash_session_id : ''
    const pdf = typeof body?.pdf_base64 === 'string' ? body.pdf_base64.replace(/\s/g, '') : ''
    if (!sessionId || !pdf) {
      return json(400, { error: 'Faltan cash_session_id o pdf_base64.', code: 'bad_request' })
    }
    if (!looksLikePdf(pdf) || base64Bytes(pdf) > MAX_PDF_BYTES) {
      return json(400, { error: 'El adjunto no es un PDF válido o es muy grande.', code: 'bad_pdf' })
    }

    // Con el cliente del usuario: si la RLS no le deja ver la sesión, no existe.
    const { data: session } = await callerClient
      .from('cash_sessions')
      .select('id, status, branch_id, cash_register_id, closed_at')
      .eq('id', sessionId)
      .maybeSingle()
    if (!session) return json(404, { error: 'Sesión de caja no encontrada.', code: 'not_found' })
    if (session.status !== 'closed') {
      return json(400, { error: 'La caja todavía está abierta.', code: 'session_open' })
    }

    const { data: branch } = await adminClient
      .from('branches')
      .select('name, company_id')
      .eq('id', session.branch_id)
      .maybeSingle()
    if (!branch?.company_id) {
      return json(400, { error: 'La sucursal no tiene empresa.', code: 'no_company' })
    }

    const { data: settings } = await adminClient
      .from('app_settings')
      .select('cash_closure_emails')
      .eq('company_id', branch.company_id)
      .maybeSingle()
    const recipients = parseRecipients(settings?.cash_closure_emails)
    if (recipients.length === 0) {
      return json(400, {
        error: 'No hay correos configurados para los cierres de caja.',
        code: 'no_recipients',
      })
    }

    let registerName: string | null = null
    if (session.cash_register_id) {
      const { data: register } = await adminClient
        .from('cash_registers')
        .select('name')
        .eq('id', session.cash_register_id)
        .maybeSingle()
      registerName = register?.name ?? null
    }

    const emailInput = {
      branchName: branch.name ?? '',
      registerName,
      closedAt: session.closed_at,
      sessionId: session.id,
    }
    const resendResponse = await fetch('https://api.resend.com/emails', {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${resendKey}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        from: resendFrom,
        to: recipients,
        subject: closureSubject(emailInput),
        html: closureHtml(emailInput),
        attachments: [{ filename: closureFilename(emailInput), content: pdf }],
      }),
    })
    if (!resendResponse.ok) {
      const detail = await resendResponse.text().catch(() => '')
      console.error('resend', resendResponse.status, detail)
      return json(502, { error: 'El servicio de correo rechazó el envío.', code: 'send_failed' })
    }

    return json(200, { sent_to: recipients })
  } catch (error) {
    console.error('send-cash-closure', error)
    return json(500, { error: 'Error inesperado al enviar el cierre.', code: 'unexpected' })
  }
})
