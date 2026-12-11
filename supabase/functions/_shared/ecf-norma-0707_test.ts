import { assertEquals } from "https://deno.land/std@0.208.0/assert/mod.ts";
import { buildAlanubePayload } from "./ecf-payload.ts";
import { NORMA_0707, splitNorma0707Items } from "./ecf-norma-0707.ts";

// Las tres líneas de FA-000001 (GeotecnicaMQ), rechazada con el error 1960.
const FA_000001 = [
  { id: "a", description: "Densidad de campo relleno", quantity: 1, unit_price: 13000, discount_amount: 0, tax_rate: 1.8, line_subtotal: 13000, line_tax: 234, line_total: 13234, itbis_mode: NORMA_0707 },
  { id: "b", description: "Inspección de vaciado, toma de probetas y transporte", quantity: 1, unit_price: 13000, discount_amount: 0, tax_rate: 1.8, line_subtotal: 13000, line_tax: 234, line_total: 13234, itbis_mode: NORMA_0707 },
  { id: "c", description: "Rotura de probetas de hormigón 10x20 cm", quantity: 18, unit_price: 350, discount_amount: 0, tax_rate: 1.8, line_subtotal: 6300, line_tax: 113.4, line_total: 6413.4, itbis_mode: NORMA_0707 },
];

Deno.test("cada línea de norma sale en 10% gravado al 18% + 90% exento", () => {
  const out = splitNorma0707Items(FA_000001);
  assertEquals(out.length, 6);
  assertEquals(out[0].line_subtotal, 1300);
  assertEquals(out[0].tax_rate, 18);
  assertEquals(out[0].line_tax, 234);
  assertEquals(out[1].id, "a:exento");
  assertEquals(out[1].line_subtotal, 11700);
  assertEquals(out[1].tax_rate, 0);
  assertEquals(out[1].line_tax, 0);
  // 18 probetas: el precio unitario cuadra con cada parte.
  assertEquals(out[4].unit_price * 18, 630);
  assertEquals(out[5].unit_price * 18, 5670);
  // Nada se pierde: misma base y mismo ITBIS.
  const sum = (k: "line_subtotal" | "line_tax") =>
    Math.round(out.reduce((a, it) => a + Number(it[k]), 0) * 100) / 100;
  assertEquals(sum("line_subtotal"), 32300);
  assertEquals(sum("line_tax"), 581.4);
});

Deno.test("el nombre conserva la marca aunque la descripción sea larga", () => {
  const [g, e] = splitNorma0707Items([{ ...FA_000001[0], description: "x".repeat(120) }]);
  assertEquals(g.description!.length, 80);
  assertEquals(g.description!.endsWith(" (gravado 10%)"), true);
  assertEquals(e.description!.endsWith(" (exento 90%)"), true);
});

Deno.test("líneas regulares, sin ITBIS o de otro modo pasan igual", () => {
  const regular = { ...FA_000001[0], itbis_mode: "regular", tax_rate: 18, line_tax: 2340 };
  const sinItbis = { ...FA_000001[0], line_tax: 0 };
  const viejo = { ...FA_000001[0], itbis_mode: undefined };
  assertEquals(splitNorma0707Items([regular, sinItbis, viejo]), [regular, sinItbis, viejo]);
});

Deno.test("el e-CF de FA-000001 cuadra: gravado 3,230 + exento 29,070 + ITBIS 581.40", () => {
  const items = splitNorma0707Items(FA_000001);
  // Igual que computeEcfBreakdown / toOrderItems de emit-document.
  const taxed = items.filter((it) => Number(it.line_tax) > 0);
  const breakdown = {
    itbisAmount: 581.4,
    taxableAmount: taxed.reduce((a, it) => a + Number(it.line_subtotal), 0),
    effectiveRatePct: 18,
    ratePctByItem: new Map(taxed.map((it) => [it.id, Number(it.tax_rate)])),
  };
  const payload = buildAlanubePayload(
    {
      id: "d", business_id: "co", order_id: "s", ncf_type: "E31", ncf_number: "E310000000002",
      customer_rnc: "017-0005894-2", customer_name: "Cliente", customer_address: null,
      subtotal: 32300, discount: 0, tax_exempt: 0, taxable_amount: 0, itbis_amount: 581.4,
      service_fee: null, tip: null, total: 32881.4, is_electronic: true, status: "active",
      alanube_document_id: null, issued_at: "2026-12-11T18:42:12Z", idempotency_key: null,
      related_document_id: null, modification_code: null, modification_reason: null,
    } as never,
    { companyName: "Emisor", rnc: "130246432", address: "Santiago" } as never,
    items.map((it) => ({
      id: it.id, product_id: null, product_name: it.description, sku: null,
      quantity: it.quantity, unit_price: it.unit_price, tax_rate: it.tax_rate,
      tax: it.line_tax, subtotal: it.line_subtotal, discounts: it.discount_amount,
    })) as never,
    breakdown as never,
  ) as Record<string, any>;

  const totals = payload.totals;
  assertEquals(totals.totalTaxedAmount, 3230);
  assertEquals(totals.i1AmountTaxed, 3230);
  assertEquals(totals.itbisS1, 18);
  assertEquals(totals.itbisTotal, 581.4);
  assertEquals(totals.exemptAmount, 29070);
  assertEquals(totals.totalAmount, 32881.4);

  // Lo que valida la DGII: cada total = suma de las líneas de su indicador.
  const byIndicator = (ind: number) =>
    Math.round(
      payload.itemDetails
        .filter((l: any) => l.billingIndicator === ind)
        .reduce((a: number, l: any) => a + l.itemAmount, 0) * 100,
    ) / 100;
  assertEquals(byIndicator(1), totals.i1AmountTaxed);
  assertEquals(byIndicator(4), totals.exemptAmount);
});
