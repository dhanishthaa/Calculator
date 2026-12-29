import type { SupabaseClient } from '@supabase/supabase-js'
import { supabase } from './supabase'

export type InvoiceCategoryCode = 'RT' | 'CG' | 'EV' | 'EX' | 'SMP' | 'SH'
export type HistoricalInventoryMethod = 'apply_current' | 'record_only' | 'reconciled'

export const invoiceCategories: Array<{ code: InvoiceCategoryCode; label: string; description: string }> = [
  { code: 'RT', label: 'Retail', description: 'Local customers and offline sales' },
  { code: 'CG', label: 'Corporate Gifting', description: 'Corporate gifting orders' },
  { code: 'EV', label: 'Event Gifting', description: 'Events and party gifting' },
  { code: 'EX', label: 'Export', description: 'International export orders' },
  { code: 'SMP', label: 'Sample Orders', description: 'Samples and promotional orders' },
  { code: 'SH', label: 'Ship Pan India', description: 'Online orders shipped across India' },
]

export type Variant = { id: string; product_id: string; name: string; sku: string | null; mrp_paise: number | null; b2b_price_paise: number | null; d2c_price_paise: number | null; average_cost_paise: number; quantity_on_hand: number; reorder_level: number; is_active: boolean; products?: { name: string } | null }
export type Invoice = { id: string; invoice_number: string | null; invoice_category_code: InvoiceCategoryCode; financial_year_code: string | null; invoice_sequence_number: number | null; customer_id: string | null; customer_name: string; customer_phone: string | null; customer_email: string | null; customer_type: string; grand_total_paise: number; discount_total_paise: number; amount_paid_paise: number; payment_status: string; payment_method: string | null; invoice_date: string; actual_sale_date: string | null; payment_date: string | null; created_at: string; modified_at: string | null; cogs_paise: number; gross_profit_paise: number; status: string; cancelled_at: string | null; cancellation_reason: string | null; historical_entry: boolean; historical_inventory_method: HistoricalInventoryMethod; inventory_applied: boolean; report_excluded: boolean }
export type Expense = { id: string; title: string; category: string; amount_paise: number; expense_date: string; vendor: string | null; payment_method: string; created_at: string }
export type Customer = { id: string; name: string; phone: string | null; email: string | null; created_at: string }
export type RecordControl = { id: string; record_type: string; record_id: string; visibility_status: 'visible' | 'hidden' | 'archived'; report_excluded: boolean; hidden_at: string | null; hide_reason: string | null; restored_at: string | null; updated_at: string }
export type SequenceEvent = { id: string; financial_year_code: string; category_code: InvoiceCategoryCode; sequence_number: number; invoice_number: string; invoice_id: string | null; status: 'issued' | 'cancelled' | 'void'; cancellation_reason: string | null; created_at: string; cancelled_at: string | null }
export type FinancialIntegrityCheck = { check_name: string; expected_value: number; actual_value: number; difference: number; status: 'ok' | 'needs_attention'; affected_records: unknown; recommended_correction: string }

export type WorkspaceSnapshot = { variants: Variant[]; invoices: Invoice[]; expenses: Expense[]; customers: Customer[]; controls: RecordControl[]; sequenceEvents: SequenceEvent[] }

const client = (): SupabaseClient => {
  if (!supabase) throw new Error('Supabase is not configured.')
  return supabase
}

export const workspaceRepository = {
  async load(): Promise<WorkspaceSnapshot> {
    const db = client()
    const [variants, invoices, expenses, customers, controls, sequenceEvents] = await Promise.all([
      db.from('product_variants').select('id,product_id,name,sku,mrp_paise,b2b_price_paise,d2c_price_paise,average_cost_paise,quantity_on_hand,reorder_level,is_active,products(name)').eq('is_active', true).order('name').limit(5000),
      db.from('invoices').select('id,invoice_number,invoice_category_code,financial_year_code,invoice_sequence_number,customer_id,customer_name,customer_phone,customer_email,customer_type,grand_total_paise,discount_total_paise,amount_paid_paise,payment_status,payment_method,invoice_date,actual_sale_date,payment_date,created_at,modified_at,cogs_paise,gross_profit_paise,status,cancelled_at,cancellation_reason,historical_entry,historical_inventory_method,inventory_applied,report_excluded').order('actual_sale_date', { ascending: false }).limit(5000),
      db.from('expenses').select('id,title,category,amount_paise,expense_date,vendor,payment_method,created_at').is('reversed_at', null).order('expense_date', { ascending: false }).limit(5000),
      db.from('customers').select('id,name,phone,email,created_at').is('archived_at', null).order('created_at', { ascending: false }).limit(5000),
      db.from('record_controls').select('id,record_type,record_id,visibility_status,report_excluded,hidden_at,hide_reason,restored_at,updated_at').limit(5000),
      db.from('invoice_sequence_events').select('id,financial_year_code,category_code,sequence_number,invoice_number,invoice_id,status,cancellation_reason,created_at,cancelled_at').order('financial_year_code', { ascending: false }).order('sequence_number').limit(5000),
    ])
    const failed = [variants, invoices, expenses, customers, controls, sequenceEvents].find(result => result.error)
    if (failed?.error) throw failed.error
    return {
      variants: (variants.data ?? []) as unknown as Variant[],
      invoices: (invoices.data ?? []) as unknown as Invoice[],
      expenses: (expenses.data ?? []) as unknown as Expense[],
      customers: (customers.data ?? []) as unknown as Customer[],
      controls: (controls.data ?? []) as unknown as RecordControl[],
      sequenceEvents: (sequenceEvents.data ?? []) as unknown as SequenceEvent[],
    }
  },
  async finalizeInvoice(payload: Record<string, unknown>, idempotencyKey: string) {
    const { data, error } = await client().rpc('finalize_sale_with_controls', { p_payload: payload, p_idempotency_key: idempotencyKey })
    if (error) throw error
    return data as string
  },
  async setVisibility(recordId: string, visibility: 'visible' | 'hidden' | 'archived', reportExcluded: boolean, reason: string) {
    const { error } = await client().rpc('set_record_visibility', { p_record_type: 'invoice', p_record_id: recordId, p_visibility: visibility, p_report_excluded: reportExcluded, p_reason: reason || null })
    if (error) throw error
  },
  async cancelInvoice(recordId: string, reason: string) {
    const { error } = await client().rpc('cancel_invoice', { p_invoice_id: recordId, p_reason: reason })
    if (error) throw error
  },
  async purgeUnusedProductVariant(variantId: string, exactVariantName: string) {
    const { data, error } = await client().rpc('purge_unused_product_variant', { p_variant_id: variantId, p_confirm_name: exactVariantName })
    if (error) throw error
    return data as { deleted: boolean; variant_id: string; product_name: string; variant_name: string }
  },
  async financialIntegrityReport(): Promise<FinancialIntegrityCheck[]> {
    const { data, error } = await client().rpc('financial_integrity_report')
    if (error) throw error
    return (data ?? []) as FinancialIntegrityCheck[]
  },
  async addExpense(input: { title: string; category: string; amount_paise: number; expense_date: string; vendor: string | null; payment_method: string; created_by: string }) {
    const { error } = await client().rpc('record_expense', {
      p_title: input.title,
      p_category: input.category,
      p_amount_paise: input.amount_paise,
      p_expense_date: input.expense_date,
      p_vendor: input.vendor,
      p_payment_method: input.payment_method,
    })
    if (error) throw error
  },
  async addProduct(input: { name: string; variant: string; sku: string | null; mrp_paise: number | null; b2b_price_paise: number | null; d2c_price_paise: number | null; reorder_level: number }) {
    const { error } = await client().rpc('create_product_variant', {
      p_product_name: input.name,
      p_variant_name: input.variant,
      p_sku: input.sku,
      p_mrp_paise: input.mrp_paise,
      p_b2b_price_paise: input.b2b_price_paise,
      p_d2c_price_paise: input.d2c_price_paise,
      p_reorder_level: input.reorder_level,
    })
    if (error) throw error
  },
  async adjustInventory(variantId: string, delta: number, reason: string, movementType: string, unitCostPaise: number) {
    const { error } = await client().rpc('adjust_inventory', { p_variant_id: variantId, p_delta: delta, p_reason: reason, p_movement_type: movementType, p_unit_cost_paise: unitCostPaise })
    if (error) throw error
  },
}

export const rawClient = client
