import { describe, expect, it } from 'vitest'
import { calculateInvoice, creditNoteBalance, grossProfit, inventoryValue, netProfit, paymentBalance, profitMarginBasisPoints, refundBalance, taxAmount } from './money'

describe('financial calculation engine reproducible cases', () => {
  it('matches expected discounted sale, tax, collection, COGS and profit figures', () => {
    const sale = calculateInvoice([
      { unitPricePaise: 150000, quantity: 2, discountKind: 'percent', discountValue: '10' },
      { unitPricePaise: 75000, quantity: 1, discountKind: 'fixed', discountValue: '50.00' },
    ], 'fixed', '100.00')
    expect(sale.grossSubtotalPaise).toBe(375000)
    expect(sale.lineDiscountsPaise).toEqual([30000, 5000])
    expect(sale.orderDiscountPaise).toBe(10000)
    expect(sale.amountDuePaise).toBe(330000)
    expect(taxAmount(sale.amountDuePaise, '18')).toBe(59400)
    expect(paymentBalance(sale.amountDuePaise + 59400, 200000)).toBe(189400)
    const cogs = inventoryValue(2, 50000) + inventoryValue(1, 25000)
    expect(cogs).toBe(125000)
    expect(grossProfit(sale.amountDuePaise, cogs)).toBe(205000)
    expect(netProfit(205000, 45000)).toBe(160000)
    expect(profitMarginBasisPoints(160000, sale.amountDuePaise)).toBe(4848)
  })

  it('checks bounded refunds and credit notes against cash already received', () => {
    expect(refundBalance(200000, 40000, 60000)).toBe(100000)
    expect(creditNoteBalance(200000, 0, 200000)).toBe(0)
    expect(() => refundBalance(200000, 180000, 30000)).toThrow('Refund exceeds the remaining paid balance.')
  })
})
