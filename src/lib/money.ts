export type DiscountKind = 'none' | 'percent' | 'fixed'

export type PricedLine = {
  unitPricePaise: number
  quantity: number
  discountKind: DiscountKind
  discountValue: string | number
}

export type InvoiceCalculation = {
  grossSubtotalPaise: number
  lineDiscountsPaise: number[]
  netLineTotalsPaise: number[]
  orderDiscountPaise: number
  orderDiscountAllocationsPaise: number[]
  totalDiscountPaise: number
  amountDuePaise: number
}

function safeNumber(value: bigint): number {
  const result = Number(value)
  if (!Number.isSafeInteger(result)) throw new Error('Calculated amount exceeds the supported INR limit.')
  return result
}

function requirePaise(value: number, name: string): bigint {
  if (!Number.isSafeInteger(value) || value < 0) throw new Error(`${name} must be a non-negative whole number of paise.`)
  return BigInt(value)
}

/** Parse a user-entered rupee amount into paise without floating-point arithmetic. */
export function parseRupees(input: string): number {
  const value = input.trim()
  if (!/^(?:0|[1-9]\d*)(?:\.\d{1,2})?$/.test(value)) throw new Error('Enter a non-negative amount with at most two decimal places.')
  const [whole, fraction = ''] = value.split('.')
  const paise = BigInt(whole) * 100n + BigInt(fraction.padEnd(2, '0'))
  return safeNumber(paise)
}

/** Format paise as INR without converting a large monetary value to a float. */
export function formatINR(paise: number): string {
  if (!Number.isSafeInteger(paise)) return '—'
  const amount = BigInt(paise)
  const negative = amount < 0n
  const absolute = negative ? -amount : amount
  const whole = absolute / 100n
  const fraction = String(absolute % 100n).padStart(2, '0')
  const groupedWhole = new Intl.NumberFormat('en-IN', { maximumFractionDigits: 0 }).format(Number(whole))
  return `${negative ? '-' : ''}₹${groupedWhole}.${fraction}`
}

/** Convert a percentage written with at most two decimal places into basis points. */
export function parsePercentBasisPoints(input: string | number): number {
  const value = String(input).trim()
  if (!/^(?:(?:0|[1-9]\d?)(?:\.\d{1,2})?|100(?:\.0{1,2})?)$/.test(value)) throw new Error('Enter a percentage from 0 to 100 with at most two decimal places.')
  const [whole, fractional = ''] = value.split('.')
  const basisPoints = Number(whole) * 100 + Number(fractional.padEnd(2, '0'))
  if (!Number.isSafeInteger(basisPoints) || basisPoints > 10000) throw new Error('Percentage cannot exceed 100%.')
  return basisPoints
}

export function discountAmount(grossPaise: number, kind: DiscountKind, value: number | string): number {
  const gross = requirePaise(grossPaise, 'Eligible amount')
  if (kind === 'none') return 0
  if (kind === 'percent') {
    const basisPoints = BigInt(parsePercentBasisPoints(value))
    return safeNumber((gross * basisPoints + 5000n) / 10000n)
  }
  const amount = typeof value === 'number' ? requirePaise(value, 'Fixed discount') : BigInt(parseRupees(value))
  if (amount > gross) throw new Error('Fixed discount cannot exceed the eligible amount.')
  return safeNumber(amount)
}

/** Allocate an order discount proportionally; any rounding remainder is assigned to the last eligible line. */
export function allocateOrderDiscount(netLineTotals: number[], orderDiscountPaise: number): number[] {
  const discount = requirePaise(orderDiscountPaise, 'Bill discount')
  const amounts = netLineTotals.map((amount, index) => requirePaise(amount, `Line ${index + 1} amount`))
  const total = amounts.reduce((sum, amount) => sum + amount, 0n)
  if (discount > total) throw new Error('Bill discount exceeds the eligible subtotal.')
  if (total === 0n) return amounts.map(() => 0)
  let allocated = 0n
  let lastEligible = -1
  amounts.forEach((amount, index) => { if (amount > 0n) lastEligible = index })
  return amounts.map((amount, index) => {
    const share = index === lastEligible ? discount - allocated : total === 0n ? 0n : discount * amount / total
    allocated += share
    return safeNumber(share)
  })
}

/** The shared billing-preview calculation. The database remains authoritative at finalization. */
export function calculateInvoice(lines: PricedLine[], orderDiscountKind: DiscountKind, orderDiscountValue: string | number): InvoiceCalculation {
  const grossLines = lines.map((line, index) => {
    if (!Number.isSafeInteger(line.quantity) || line.quantity <= 0) throw new Error(`Line ${index + 1} quantity must be a positive whole number.`)
    return safeNumber(requirePaise(line.unitPricePaise, `Line ${index + 1} price`) * BigInt(line.quantity))
  })
  const lineDiscountsPaise = lines.map((line, index) => discountAmount(grossLines[index], line.discountKind, line.discountValue))
  const netLineTotalsPaise = grossLines.map((gross, index) => gross - lineDiscountsPaise[index])
  const eligible = safeNumber(netLineTotalsPaise.reduce((sum, amount) => sum + BigInt(amount), 0n))
  const orderDiscountPaise = discountAmount(eligible, orderDiscountKind, orderDiscountValue)
  const orderDiscountAllocationsPaise = allocateOrderDiscount(netLineTotalsPaise, orderDiscountPaise)
  const grossSubtotalPaise = safeNumber(grossLines.reduce((sum, amount) => sum + BigInt(amount), 0n))
  const totalDiscountPaise = safeNumber(lineDiscountsPaise.reduce((sum, amount) => sum + BigInt(amount), 0n) + BigInt(orderDiscountPaise))
  return {
    grossSubtotalPaise,
    lineDiscountsPaise,
    netLineTotalsPaise,
    orderDiscountPaise,
    orderDiscountAllocationsPaise,
    totalDiscountPaise,
    amountDuePaise: eligible - orderDiscountPaise,
  }
}

export function taxAmount(taxablePaise: number, taxRatePercent: string | number): number {
  const base = requirePaise(taxablePaise, 'Taxable amount')
  const rate = BigInt(parsePercentBasisPoints(taxRatePercent))
  return safeNumber((base * rate + 5000n) / 10000n)
}

export function paymentBalance(totalPaise: number, paidPaise: number): number {
  const total = requirePaise(totalPaise, 'Invoice total')
  const paid = requirePaise(paidPaise, 'Paid amount')
  if (paid > total) throw new Error('Payment cannot exceed the invoice total.')
  return safeNumber(total - paid)
}

export function inventoryValue(quantity: number, unitCostPaise: number): number {
  if (!Number.isSafeInteger(quantity) || quantity < 0) throw new Error('Inventory quantity must be a non-negative whole number.')
  return safeNumber(BigInt(quantity) * requirePaise(unitCostPaise, 'Unit cost'))
}

export function costOfGoodsSold(quantity: number, unitCostPaise: number): number {
  return inventoryValue(quantity, unitCostPaise)
}

export function grossProfit(netSalesPaise: number, cogsPaise: number): number {
  const sales = requirePaise(netSalesPaise, 'Net sales')
  const cogs = requirePaise(cogsPaise, 'COGS')
  return safeNumber(sales - cogs)
}

export function netProfit(grossProfitPaise: number, expensePaise: number): number {
  if (!Number.isSafeInteger(grossProfitPaise)) throw new Error('Gross profit must be whole paise.')
  const expenses = requirePaise(expensePaise, 'Expenses')
  return safeNumber(BigInt(grossProfitPaise) - expenses)
}

export function profitMarginBasisPoints(profitPaise: number, revenuePaise: number): number | null {
  if (!Number.isSafeInteger(profitPaise) || !Number.isSafeInteger(revenuePaise) || revenuePaise < 0) throw new Error('Profit and revenue must be whole paise.')
  if (revenuePaise === 0) return null
  return safeNumber((BigInt(profitPaise) * 10000n) / BigInt(revenuePaise))
}

export function aggregateExpenses(amountsPaise: number[]): number {
  return safeNumber(amountsPaise.reduce((sum, amount, index) => sum + requirePaise(amount, `Expense ${index + 1}`), 0n))
}

export function refundBalance(totalPaidPaise: number, alreadyRefundedPaise: number, requestedRefundPaise: number): number {
  const paid = requirePaise(totalPaidPaise, 'Paid amount')
  const refunded = requirePaise(alreadyRefundedPaise, 'Previously refunded amount')
  const requested = requirePaise(requestedRefundPaise, 'Refund amount')
  if (refunded > paid || requested > paid - refunded) throw new Error('Refund exceeds the remaining paid balance.')
  return safeNumber(paid - refunded - requested)
}

export const creditNoteBalance = refundBalance

/** Sum signed whole-paise values without intermediate Number overflow. */
export function sumPaise(values: number[]): number {
  const total = values.reduce((sum, value, index) => {
    if (!Number.isSafeInteger(value)) throw new Error(`Amount ${index + 1} must be whole paise.`)
    return sum + BigInt(value)
  }, 0n)
  return safeNumber(total)
}
