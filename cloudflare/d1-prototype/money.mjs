export const MAX_CENTS = 999_999_999_999
const PERCENT_DENOMINATOR = 1_000_000n

export function decimalUnits(value, places, max = MAX_CENTS) {
  if (typeof value !== 'string' || value.length > 32 || !/^\d+(?:\.\d+)?$/.test(value)) {
    throw new RangeError('Expected a non-negative decimal string')
  }
  const [whole, fraction = ''] = value.split('.')
  const kept = fraction.slice(0, places).padEnd(places, '0')
  const roundUp = (fraction[places] ?? '0') >= '5'
  const units = BigInt(whole + kept) + BigInt(roundUp)
  if (units > BigInt(max)) throw new RangeError('Amount exceeds its precision')
  return Number(units)
}

export function chargeCents(baseCents, percentUnits) {
  const amount = BigInt(baseCents) * BigInt(percentUnits)
  return Number((amount + PERCENT_DENOMINATOR / 2n) / PERCENT_DENOMINATOR)
}
