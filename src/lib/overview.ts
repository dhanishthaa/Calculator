export type ProfitInvoice = {
  grand_total_paise: number
  cogs_paise: number
  gross_profit_paise: number
}

export function summarizeProfit(invoices: ProfitInvoice[]) {
  const incompleteInvoiceCount = invoices.filter(invoice =>
    invoice.grand_total_paise > 0 && invoice.cogs_paise === 0 && invoice.gross_profit_paise === 0,
  ).length

  return {
    isComplete: incompleteInvoiceCount === 0,
    incompleteInvoiceCount,
    cogsPaise: invoices.reduce((sum, invoice) => sum + invoice.cogs_paise, 0),
    grossProfitPaise: invoices.reduce((sum, invoice) => sum + invoice.gross_profit_paise, 0),
  }
}
