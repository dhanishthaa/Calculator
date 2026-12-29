export const ISTH_CATEGORIES = ['RT', 'CG', 'EV', 'EX', 'SMP', 'SH'] as const
export type IsthCategory = typeof ISTH_CATEGORIES[number]

/** Indian financial year short code: 1 April 2026 through 31 March 2027 is 26. */
export function financialYearCode(value: string | Date): string {
  const date = typeof value === 'string' ? new Date(`${value.slice(0, 10)}T12:00:00Z`) : value
  if (Number.isNaN(date.getTime())) throw new Error('Invalid transaction date.')
  const year = date.getUTCFullYear() - (date.getUTCMonth() < 3 ? 1 : 0)
  return String(year).slice(-2)
}

export function invoiceNumber(category: IsthCategory, value: string | Date, sequence: number): string {
  if (!ISTH_CATEGORIES.includes(category)) throw new Error('Unsupported ISTH invoice category.')
  if (!Number.isSafeInteger(sequence) || sequence < 1) throw new Error('Invoice sequence must be a positive integer.')
  return `ISTH-${category}-${financialYearCode(value)}/${String(sequence).padStart(4, '0')}`
}

export type Visibility = 'visible' | 'hidden' | 'archived'

export function reportable(visibility: Visibility, reportExcluded: boolean, cancelled: boolean): boolean {
  return visibility !== 'archived' && !reportExcluded && !cancelled
}

export type ReportControlState = { visibility_status?: Visibility | null; report_excluded?: boolean | null }
export type ReportableInvoice = { cancelled_at?: string | null; report_excluded?: boolean | null }

/** One policy shared by dashboards, calendars, customer metrics and ordinary reports. */
export function isInvoiceReportable(invoice: ReportableInvoice, control?: ReportControlState | null): boolean {
  return reportable(control?.visibility_status ?? 'visible', Boolean(control?.report_excluded || invoice.report_excluded), Boolean(invoice.cancelled_at))
}
