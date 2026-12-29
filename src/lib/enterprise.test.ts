import { describe, expect, it } from 'vitest'
import { financialYearCode, invoiceNumber, isInvoiceReportable, reportable } from './enterprise'

describe('ISTH enterprise controls', () => {
  it('uses Indian financial-year boundaries', () => {
    expect(financialYearCode('2026-03-31')).toBe('25')
    expect(financialYearCode('2026-04-01')).toBe('26')
    expect(financialYearCode('2027-03-31')).toBe('26')
    expect(financialYearCode('2027-04-01')).toBe('27')
  })

  it('keeps category sequences independent and formats issued numbers', () => {
    expect(invoiceNumber('RT', '2026-04-01', 1)).toBe('ISTH-RT-26/0001')
    expect(invoiceNumber('CG', '2026-04-01', 1)).toBe('ISTH-CG-26/0001')
    expect(invoiceNumber('RT', '2026-04-01', 12)).toBe('ISTH-RT-26/0012')
  })

  it('distinguishes presentation hiding from report exclusion', () => {
    expect(reportable('hidden', false, false)).toBe(true)
    expect(reportable('hidden', true, false)).toBe(false)
    expect(reportable('visible', false, true)).toBe(false)
    expect(reportable('archived', false, false)).toBe(false)
    expect(isInvoiceReportable({ cancelled_at: null, report_excluded: false }, null)).toBe(true)
    expect(isInvoiceReportable({ cancelled_at: null, report_excluded: false }, { visibility_status: 'archived' })).toBe(false)
    expect(isInvoiceReportable({ cancelled_at: null, report_excluded: false }, { visibility_status: 'hidden', report_excluded: true })).toBe(false)
    expect(isInvoiceReportable({ cancelled_at: '2026-06-01', report_excluded: false })).toBe(false)
  })
})
