// Correo del cierre de caja (función send-cash-closure, migración 116).
// Lógica pura: se prueba con `deno test` sin red ni base.

export const MAX_RECIPIENTS = 5
export const MAX_PDF_BYTES = 2_000_000

const EMAIL_RE = /^[^\s@,;]+@[^\s@,;]+\.[^\s@,;]+$/

/** `app_settings.cash_closure_emails` → correos válidos, sin repetir, máx. 5. */
export function parseRecipients(raw: string | null | undefined): string[] {
  const seen = new Set<string>()
  for (const part of (raw ?? '').split(/[\s,;]+/)) {
    const email = part.trim().toLowerCase()
    if (EMAIL_RE.test(email)) seen.add(email)
  }
  return [...seen].slice(0, MAX_RECIPIENTS)
}

/** Bytes reales de un base64 (sin decodificarlo). */
export function base64Bytes(b64: string): number {
  const clean = b64.replace(/\s/g, '')
  const padding = clean.endsWith('==') ? 2 : clean.endsWith('=') ? 1 : 0
  return Math.floor((clean.length * 3) / 4) - padding
}

/** El PDF que manda la app empieza con `%PDF` (JVBERi en base64). */
export function looksLikePdf(b64: string): boolean {
  return b64.replace(/\s/g, '').startsWith('JVBERi')
}

export function formatDominicanDateTime(iso: string | null | undefined): string {
  if (!iso) return ''
  const date = new Date(iso)
  if (Number.isNaN(date.getTime())) return ''
  return new Intl.DateTimeFormat('es-DO', {
    timeZone: 'America/Santo_Domingo',
    day: '2-digit',
    month: '2-digit',
    year: 'numeric',
    hour: '2-digit',
    minute: '2-digit',
  }).format(date)
}

function escapeHtml(text: string): string {
  return text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
}

export interface ClosureEmailInput {
  branchName: string
  registerName?: string | null
  closedAt?: string | null
  sessionId: string
}

export function closureSubject(input: ClosureEmailInput): string {
  const parts = ['Cierre de caja', input.branchName.trim()]
  const register = input.registerName?.trim()
  if (register) parts.push(register)
  const when = formatDominicanDateTime(input.closedAt)
  if (when) parts.push(when)
  return parts.filter(Boolean).join(' · ')
}

export function closureFilename(input: ClosureEmailInput): string {
  return `cierre-caja-${input.sessionId.slice(0, 8)}.pdf`
}

export function closureHtml(input: ClosureEmailInput): string {
  const register = input.registerName?.trim()
  const when = formatDominicanDateTime(input.closedAt)
  const rows = [
    ['Sucursal', input.branchName.trim()],
    ...(register ? [['Caja', register]] : []),
    ...(when ? [['Cierre', when]] : []),
  ]
    .map(
      ([label, value]) =>
        `<tr><td style="padding:4px 12px 4px 0;color:#66798e;">${escapeHtml(label)}</td>` +
        `<td style="padding:4px 0;font-weight:bold;">${escapeHtml(value)}</td></tr>`,
    )
    .join('')
  return (
    '<div style="font-family:Arial,Helvetica,sans-serif;color:#1d2631;font-size:15px;">' +
    '<p>Se cerró una caja. El cuadre completo va en el PDF adjunto.</p>' +
    `<table role="presentation" cellpadding="0" cellspacing="0">${rows}</table>` +
    '<p style="color:#66798e;font-size:13px;">Este correo se envía solo en cada cierre. ' +
    'Para cambiar quién lo recibe: Configuración → Correos para los cierres de caja.</p>' +
    '</div>'
  )
}
