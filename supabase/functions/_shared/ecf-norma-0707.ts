// Norma 07-2007 (servicios de construcción) en el e-CF.
//
// En la venta la línea guarda la base COMPLETA (`line_subtotal`) y la tasa
// efectiva 1.8 (18% sobre el 10%). Mandada así, la DGII la ve como línea
// EXENTA (1.8 no es una tasa de ITBIS) con un ITBIS al 2% en el encabezado, y
// la rechaza: "[1960] El campo MontoExento ... no es válido" (FA-000001 de
// GeotecnicaMQ, 11 dic 2026).
//
// La DGII cuadra cada total contra la suma de las líneas de su indicador, así
// que la línea se declara en dos: el 10% gravado al 18% (lleva todo el ITBIS
// cobrado) y el 90% restante exento.

export const NORMA_0707 = "norma_07_2007";

/** Parte gravada de la base: el 10%. */
const GRAVADO_RATIO = 0.10;

/** Nombre del ítem en el e-CF (NombreItem, máx. 80). */
const ITEM_NAME_MAX = 80;

export interface NormaSaleItem {
  id: string;
  description: string | null;
  quantity: number;
  unit_price: number;
  discount_amount: number | null;
  tax_rate: number | null;
  line_subtotal: number | null;
  line_tax: number | null;
  line_total: number | null;
  itbis_mode?: string | null;
}

const r2 = (n: number) => Math.round((n + Number.EPSILON) * 100) / 100;

function nameWith(description: string | null, suffix: string): string {
  const base = (description ?? "Servicio").trim();
  return base.slice(0, ITEM_NAME_MAX - suffix.length) + suffix;
}

/**
 * Parte cada línea de Norma 07-2007 con ITBIS en su porción gravada (10%, al
 * 18%) y su porción exenta (90%). Las demás líneas pasan igual.
 */
export function splitNorma0707Items<T extends NormaSaleItem>(items: T[]): T[] {
  return items.flatMap((it) => {
    const tax = Number(it.line_tax ?? 0);
    const base = Number(it.line_subtotal ?? 0);
    if (it.itbis_mode !== NORMA_0707 || tax <= 0 || base <= 0) return [it];

    const qty = Number(it.quantity ?? 1) || 1;
    const gravado = r2(base * GRAVADO_RATIO);
    const exento = r2(base - gravado);
    const discount = Number(it.discount_amount ?? 0);
    const gravadoDiscount = r2(discount * GRAVADO_RATIO);

    return [
      {
        ...it,
        description: nameWith(it.description, " (gravado 10%)"),
        unit_price: r2(gravado / qty),
        discount_amount: gravadoDiscount,
        tax_rate: 18,
        line_subtotal: gravado,
        line_tax: tax,
        line_total: r2(gravado + tax),
      },
      {
        ...it,
        id: `${it.id}:exento`,
        description: nameWith(it.description, " (exento 90%)"),
        unit_price: r2(exento / qty),
        discount_amount: r2(discount - gravadoDiscount),
        tax_rate: 0,
        line_subtotal: exento,
        line_tax: 0,
        line_total: exento,
      },
    ];
  });
}
