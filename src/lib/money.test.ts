import { describe, expect, it } from 'vitest'
import {
  aggregateExpenses,
  allocateOrderDiscount,
  calculateInvoice,
  costOfGoodsSold,
  creditNoteBalance,
  discountAmount,
  formatINR,
  grossProfit,
  inventoryValue,
  netProfit,
  parsePercentBasisPoints,
  parseRupees,
  paymentBalance,
  profitMarginBasisPoints,
  refundBalance,
  taxAmount,
} from './money'

describe('decimal-safe INR financial engine', () => {
  it('parses rupees into paise using exact integer arithmetic', () => {
    expect(parseRupees('1000')).toBe(100000)
    expect(parseRupees('12.3')).toBe(1230)
    expect(parseRupees('0.05')).toBe(5)
    expect(parseRupees('90071992547409.91')).toBe(Number.MAX_SAFE_INTEGER)
    expect(() => parseRupees('90071992547409.92')).toThrow()
    expect(() => parseRupees('1.001')).toThrow()
    expect(() => parseRupees('-1')).toThrow()
  })

  it('formats INR without a float conversion for large supported amounts', () => {
    expect(formatINR(123456)).toBe('₹1,234.56')
    expect(formatINR(Number.MAX_SAFE_INTEGER)).toContain('.91')
    expect(formatINR(1.5)).toBe('—')
  })

  it('applies fixed and percentage discounts with half-up paise rounding', () => {
    expect(parsePercentBasisPoints('12.35')).toBe(1235)
    expect(parsePercentBasisPoints('100')).toBe(10000)
    expect(parsePercentBasisPoints('100.00')).toBe(10000)
    expect(discountAmount(100001, 'percent', '12.35')).toBe(12350)
    expect(discountAmount(100000, 'percent', '40')).toBe(40000)
    expect(discountAmount(100000, 'fixed', 20000)).toBe(20000)
    expect(() => discountAmount(1000, 'percent', '101')).toThrow()
    expect(() => discountAmount(1000, 'fixed', 1001)).toThrow()
    expect(() => parsePercentBasisPoints('1.234')).toThrow()
  })

  it('allocates bill discounts proportionally and preserves every paise', () => {
    expect(allocateOrderDiscount([10000, 20000, 30000], 10001)).toEqual([1666, 3333, 5002])
    expect(allocateOrderDiscount([0, 0], 0)).toEqual([0, 0])
    expect(allocateOrderDiscount([0, 10, 0], 3)).toEqual([0, 3, 0])
    expect(() => allocateOrderDiscount([100], 101)).toThrow()
  })

  it('centralizes line discounts, order discounts, and discount allocation', () => {
    const calculation = calculateInvoice([
      { unitPricePaise: 10000, quantity: 2, discountKind: 'percent', discountValue: '10' },
      { unitPricePaise: 5000, quantity: 1, discountKind: 'fixed', discountValue: '5.00' },
    ], 'percent', '10')
    expect(calculation).toEqual({
      grossSubtotalPaise: 25000,
      lineDiscountsPaise: [2000, 500],
      netLineTotalsPaise: [18000, 4500],
      orderDiscountPaise: 2250,
      orderDiscountAllocationsPaise: [1800, 450],
      totalDiscountPaise: 4750,
      amountDuePaise: 20250,
    })
    expect(() => calculateInvoice([{ unitPricePaise: Number.MAX_SAFE_INTEGER, quantity: 2, discountKind: 'none', discountValue: '' }], 'none', '')).toThrow()
  })

  it('calculates tax and payment balance with a consistent half-up rule', () => {
    expect(taxAmount(10001, '18')).toBe(1800)
    expect(taxAmount(5, '10')).toBe(1)
    expect(paymentBalance(10000, 2500)).toBe(7500)
    expect(() => paymentBalance(100, 101)).toThrow()
  })

  it('calculates inventory valuation, COGS, gross and net profit, margins and expenses', () => {
    expect(inventoryValue(3, 1250)).toBe(3750)
    expect(costOfGoodsSold(4, 2000)).toBe(8000)
    expect(grossProfit(15000, 8000)).toBe(7000)
    expect(netProfit(7000, 2500)).toBe(4500)
    expect(profitMarginBasisPoints(4500, 15000)).toBe(3000)
    expect(profitMarginBasisPoints(1, 0)).toBeNull()
    expect(aggregateExpenses([100, 200, 300])).toBe(600)
  })

  it('bounds refunds and credit notes against previously collected funds', () => {
    expect(refundBalance(10000, 2000, 3000)).toBe(5000)
    expect(creditNoteBalance(10000, 0, 10000)).toBe(0)
    expect(() => refundBalance(10000, 8000, 3000)).toThrow()
  })
})
