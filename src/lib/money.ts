export type DiscountKind = 'none' | 'percent' | 'fixed'

/** Parse a user-entered rupee amount without using floating point. */
export function parseRupees(input: string): number {
  const value = input.trim()
  if (!/^(?:0|[1-9]\d*)(?:\.\d{1,2})?$/.test(value)) throw new Error('Enter a non-negative amount with at most two decimal places.')
  const [whole, fraction = ''] = value.split('.')
  const paise = Number(whole) * 100 + Number(fraction.padEnd(2, '0'))
  if (!Number.isSafeInteger(paise)) throw new Error('Amount is too large.')
  return paise
}

export function formatINR(paise: number): string {
  if (!Number.isSafeInteger(paise)) return '—'
  return new Intl.NumberFormat('en-IN', { style: 'currency', currency: 'INR', maximumFractionDigits: 2 }).format(paise / 100)
}

export function discountAmount(grossPaise: number, kind: DiscountKind, value: number): number {
  if (!Number.isSafeInteger(grossPaise) || grossPaise < 0 || !Number.isFinite(value) || value < 0) throw new Error('Invalid discount input.')
  if (kind === 'none') return 0
  if (kind === 'percent') {
    if (value > 100) throw new Error('Percentage discount cannot exceed 100%.')
    return Math.round(grossPaise * value / 100)
  }
  const amount = Math.round(value)
  if (amount > grossPaise) throw new Error('Fixed discount cannot exceed the eligible amount.')
  return amount
}

export function allocateOrderDiscount(netLineTotals: number[], orderDiscountPaise: number): number[] {
  if (!Number.isSafeInteger(orderDiscountPaise) || orderDiscountPaise < 0) throw new Error('Invalid bill discount.')
  const total = netLineTotals.reduce((sum, amount) => sum + amount, 0)
  if (netLineTotals.some(n => !Number.isSafeInteger(n) || n < 0) || orderDiscountPaise > total) throw new Error('Bill discount exceeds the eligible subtotal.')
  if (total === 0) return netLineTotals.map(() => 0)
  let allocated = 0
  return netLineTotals.map((amount, index) => {
    const share = index === netLineTotals.length - 1 ? orderDiscountPaise - allocated : Math.floor(orderDiscountPaise * amount / total)
    allocated += share
    return share
  })
}
