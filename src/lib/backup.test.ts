import { describe, expect, it } from 'vitest'
import { BACKUP_TABLES, backupCounts, validateBackup, type BackupPayload } from './backup'

const sample: BackupPayload = {
  metadata: { tables: ['invoices', 'inventory_cost_layers'], record_counts: { invoices: 1, inventory_cost_layers: 2 } },
  data: { invoices: [{ id: 'inv-1' }], inventory_cost_layers: [{ id: 'layer-1' }, { id: 'layer-2' }] },
}

describe('portable backup validation', () => {
  it('accepts supported records when metadata counts match exactly', () => {
    expect(validateBackup(sample)).toBe(sample)
    expect(backupCounts(sample).inventory_cost_layers).toBe(2)
    expect(BACKUP_TABLES).toContain('record_control_history')
    expect(BACKUP_TABLES).toContain('sale_idempotency')
  })

  it('rejects mismatched table counts rather than calling a truncated export complete', () => {
    expect(() => validateBackup({ ...sample, metadata: { ...sample.metadata, record_counts: { invoices: 2, inventory_cost_layers: 2 } } })).toThrow('Backup count mismatch for invoices')
  })

  it('rejects unsupported table names', () => {
    expect(() => validateBackup({ metadata: { tables: ['secrets'] }, data: {} })).toThrow('unsupported tables')
  })
})
