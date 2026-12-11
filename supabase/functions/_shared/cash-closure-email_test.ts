import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts'

import {
  base64Bytes,
  closureHtml,
  closureSubject,
  formatDominicanDateTime,
  looksLikePdf,
  parseRecipients,
} from './cash-closure-email.ts'

Deno.test('parseRecipients: separa, limpia, quita repetidos e inválidos', () => {
  assertEquals(
    parseRecipients(' Dueno@Negocio.com, contador@negocio.com;dueno@negocio.com\nmalo, @x.com '),
    ['dueno@negocio.com', 'contador@negocio.com'],
  )
  assertEquals(parseRecipients(null), [])
  assertEquals(parseRecipients(''), [])
})

Deno.test('parseRecipients: máximo 5', () => {
  const many = Array.from({ length: 8 }, (_, i) => `c${i}@x.com`).join(',')
  assertEquals(parseRecipients(many).length, 5)
})

Deno.test('base64Bytes y looksLikePdf', () => {
  const b64 = btoa('%PDF-1.4 hola')
  assertEquals(base64Bytes(b64), '%PDF-1.4 hola'.length)
  assertEquals(looksLikePdf(b64), true)
  assertEquals(looksLikePdf(btoa('<html>')), false)
})

Deno.test('fecha en hora dominicana (UTC-4)', () => {
  // 22:30 UTC = 6:30 p. m. en Santo Domingo.
  const text = formatDominicanDateTime('2026-12-10T22:30:00Z')
  assertEquals(text.includes('10/12/2026'), true)
  assertEquals(text.includes('06:30'), true)
})

Deno.test('asunto y cuerpo con caja; el cuerpo escapa HTML', () => {
  const input = {
    branchName: 'Principal <b>',
    registerName: 'Caja 1',
    closedAt: '2026-12-10T22:30:00Z',
    sessionId: 'abcdef1234',
  }
  assertEquals(closureSubject(input).startsWith('Cierre de caja · Principal <b> · Caja 1 · '), true)
  const html = closureHtml(input)
  assertEquals(html.includes('Principal &lt;b&gt;'), true)
  assertEquals(html.includes('<b>'), false)
})
