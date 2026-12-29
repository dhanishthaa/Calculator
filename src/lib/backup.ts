import JSZip from 'jszip'
import * as XLSX from 'xlsx'
import { rawClient } from './repositories'

export const BACKUP_TABLES = ['products','product_variants','stock_movements','inventory_cost_layers','invoices','invoice_lines','customers','suppliers','purchase_orders','purchase_order_lines','expenses','payments','accounting_entries','invoice_sequence_events','invoice_sequences','audit_logs','business_settings','custom_categories','record_controls','record_control_history','sale_idempotency','backup_history'] as const
export type BackupTable = typeof BACKUP_TABLES[number]
export type BackupPayload = { metadata: Record<string, unknown>; data: Partial<Record<BackupTable, unknown[]>> }

const toCsv = (rows: unknown[]) => {
  if (!rows.length) return ''
  const objects = rows as Array<Record<string, unknown>>
  const keys = [...new Set(objects.flatMap(row => Object.keys(row)))]
  const quote = (value: unknown) => `"${String(value ?? '').replaceAll('"', '""')}"`
  return [keys.map(quote).join(','), ...objects.map(row => keys.map(key => quote(typeof row[key] === 'object' ? JSON.stringify(row[key]) : row[key])).join(','))].join('\n')
}

const counts = (data: Partial<Record<BackupTable, unknown[]>>) => Object.fromEntries(BACKUP_TABLES.map(table => [table, data[table]?.length ?? 0]))

export async function collectBackup(): Promise<BackupPayload> {
  const db = rawClient()
  const pageSize = 1000
  const results = await Promise.all(BACKUP_TABLES.map(async table => {
    const rows: unknown[] = []
    for (let from = 0; ; from += pageSize) {
      const { data, error } = await db.from(table).select('*').range(from, from + pageSize - 1)
      if (error) return { data: null, error }
      rows.push(...(data ?? []))
      if (!data || data.length < pageSize) return { data: rows, error: null }
    }
  }))
  const failed = results.find(result => result.error)
  if (failed?.error) throw failed.error
  const data = Object.fromEntries(BACKUP_TABLES.map((table, index) => [table, results[index].data ?? []])) as Partial<Record<BackupTable, unknown[]>>
  return {
    metadata: {
      export_timestamp: new Date().toISOString(),
      application_version: '0.3.0',
      schema_version: '20261229162000',
      provider: 'Supabase PostgreSQL',
      export_completion_status: 'completed',
      record_counts: counts(data),
      included_archived_and_hidden_records: true,
      tables: [...BACKUP_TABLES],
      note: 'Each supported table was paginated to completion. Reads are not a single PostgreSQL snapshot; compare reconciliation results before relying on cross-table totals.',
    },
    data,
  }
}

export async function downloadJsonBackup(payload: BackupPayload) {
  const blob = new Blob([JSON.stringify(payload, null, 2)], { type: 'application/json' })
  download(blob, `ISTH_BACKUP_${stamp()}.json`)
}

export async function downloadXlsxBackup(payload: BackupPayload) {
  const workbook = XLSX.utils.book_new()
  for (const table of BACKUP_TABLES) {
    const rows = (payload.data[table] ?? []) as Array<Record<string, unknown>>
    const sheet = XLSX.utils.json_to_sheet(rows.length ? rows : [{ _empty: true }])
    XLSX.utils.book_append_sheet(workbook, sheet, table.slice(0, 31))
  }
  const bytes = XLSX.write(workbook, { bookType: 'xlsx', type: 'array' })
  download(new Blob([bytes], { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' }), `ISTH_BACKUP_${stamp()}.xlsx`)
}

export async function downloadZipBackup(payload: BackupPayload) {
  const zip = new JSZip()
  zip.file('metadata.json', JSON.stringify(payload.metadata, null, 2))
  zip.file('README.txt', 'ISTH portable backup. JSON files contain all supported exported records, including inventory cost layers, control history, and backup metadata, plus archived and hidden records where the authenticated owner had access. Reads are paginated but not a single PostgreSQL snapshot. Import only after validating schema compatibility and reviewing conflicts. Authentication and role assignments are intentionally not included.\n')
  for (const table of BACKUP_TABLES) {
    const folder = table === 'business_settings' ? 'application_settings' : table
    zip.folder(folder)?.file(`${table}.json`, JSON.stringify(payload.data[table] ?? [], null, 2))
    zip.folder(folder)?.file(`${table}.csv`, toCsv(payload.data[table] ?? []))
  }
  download(await zip.generateAsync({ type: 'blob' }), `ISTH_BACKUP_${stamp()}.zip`)
}

export async function readBackupFile(file: File): Promise<BackupPayload> {
  if (file.name.toLowerCase().endsWith('.zip')) {
    const zip = await JSZip.loadAsync(file)
    const metadataFile = zip.file('metadata.json')
    if (!metadataFile) throw new Error('Backup ZIP is missing metadata.json.')
    const metadata = JSON.parse(await metadataFile.async('text')) as Record<string, unknown>
    const data: Partial<Record<BackupTable, unknown[]>> = {}
    for (const table of BACKUP_TABLES) {
      const path = `${table === 'business_settings' ? 'application_settings' : table}/${table}.json`
      const entry = zip.file(path)
      if (entry) data[table] = JSON.parse(await entry.async('text')) as unknown[]
    }
    return validateBackup({ metadata, data })
  }
  const parsed = JSON.parse(await file.text()) as BackupPayload
  return validateBackup(parsed)
}

export function validateBackup(payload: BackupPayload): BackupPayload {
  if (!payload || typeof payload !== 'object' || !payload.metadata || !payload.data) throw new Error('Backup must contain metadata and data sections.')
  const listed = Array.isArray(payload.metadata.tables) ? payload.metadata.tables : []
  const unknown = listed.filter(table => !BACKUP_TABLES.includes(table as BackupTable))
  if (unknown.length) throw new Error(`Backup contains unsupported tables: ${unknown.join(', ')}`)
  const declaredCounts = payload.metadata.record_counts
  if (declaredCounts && typeof declaredCounts === 'object') {
    for (const table of listed as BackupTable[]) {
      const expected = (declaredCounts as Record<string, unknown>)[table]
      const actual = payload.data[table]?.length ?? 0
      if (expected !== undefined && Number(expected) !== actual) {
        throw new Error(`Backup count mismatch for ${table}: metadata says ${String(expected)}, but ${actual} record(s) were loaded.`)
      }
    }
  }
  for (const table of listed as BackupTable[]) {
    if (payload.data[table] !== undefined && !Array.isArray(payload.data[table])) throw new Error(`Backup table ${table} must contain an array of records.`)
  }
  return payload
}

export const backupCounts = (payload: BackupPayload) => counts(payload.data)

function stamp() { return new Date().toISOString().replaceAll(':', '').replaceAll('.', '') }
function download(blob: Blob, name: string) { const url = URL.createObjectURL(blob); const link = document.createElement('a'); link.href = url; link.download = name; link.click(); setTimeout(() => URL.revokeObjectURL(url), 1000) }
