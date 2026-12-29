import { describe, expect, it } from 'vitest'
import { summarizeProfit } from './overview'

describe('summarizeProfit', () => {
  it('marks old revenue with no cost or saved profit as incomplete', () => {
    const summary = summarizeProfit([
      { grand_total_paise: 719400, cogs_paise: 0, gross_profit_paise: 0 },
      { grand_total_paise: 329700, cogs_paise: 0, gross_profit_paise: 0 },
    ])

    expect(summary.isComplete).toBe(false)
    expect(summary.incompleteInvoiceCount).toBe(2)
    expect(summary.grossProfitPaise).toBe(0)
  })

  it('uses explicit saved profit for current invoices, including a zero-cost sale', () => {
    const summary = summarizeProfit([
      { grand_total_paise: 10000, cogs_paise: 4000, gross_profit_paise: 6000 },
      { grand_total_paise: 5000, cogs_paise: 0, gross_profit_paise: 5000 },
    ])

    expect(summary.isComplete).toBe(true)
    expect(summary.incompleteInvoiceCount).toBe(0)
    expect(summary.cogsPaise).toBe(4000)
    expect(summary.grossProfitPaise).toBe(11000)
  })

  it('treats a recorded break-even invoice as complete', () => {
    const summary = summarizeProfit([
      { grand_total_paise: 10000, cogs_paise: 10000, gross_profit_paise: 0 },
    ])

    expect(summary.isComplete).toBe(true)
    expect(summary.incompleteInvoiceCount).toBe(0)
  })
})
