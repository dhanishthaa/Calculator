import type { SupabaseClient } from '@supabase/supabase-js'
import { supabase } from './supabase'
import type { InventoryCategory } from './catalogue'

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

export type ProductSummary = { id: string; name: string; category: InventoryCategory; collection_name: string | null; product_code: number | null; fragrance_code: string | null; description: string | null; active: boolean; archived_at: string | null }
export type Variant = {
  id: string
  product_id: string
  name: string
  sku: string | null
  category: InventoryCategory
  variant_type: 'P' | 'O' | null
  size_ml: number | null
  original_mrp: number | string | null
  mrp_paise: number | null
  b2b_price_paise: number | null
  d2c_price_paise: number | null
  average_cost_paise: number
  quantity_on_hand: number
  reorder_level: number
  is_active: boolean
  products?: ProductSummary | null
}
export type Invoice = { id: string; invoice_number: string | null; invoice_category_code: InvoiceCategoryCode; financial_year_code: string | null; invoice_sequence_number: number | null; customer_id: string | null; customer_name: string; customer_phone: string | null; customer_email: string | null; customer_type: string; grand_total_paise: number; discount_total_paise: number; amount_paid_paise: number; payment_status: string; payment_method: string | null; invoice_date: string; actual_sale_date: string | null; payment_date: string | null; created_at: string; modified_at: string | null; cogs_paise: number; gross_profit_paise: number; status: string; cancelled_at: string | null; cancellation_reason: string | null; historical_entry: boolean; historical_inventory_method: HistoricalInventoryMethod; inventory_applied: boolean; report_excluded: boolean }
export type Expense = { id: string; title: string; category: string; amount_paise: number; expense_date: string; vendor: string | null; payment_method: string; created_at: string }
export type Customer = { id: string; name: string; phone: string | null; email: string | null; created_at: string }
export type RecordControl = { id: string; record_type: string; record_id: string; visibility_status: 'visible' | 'hidden' | 'archived'; report_excluded: boolean; hidden_at: string | null; hide_reason: string | null; restored_at: string | null; updated_at: string }
export type SequenceEvent = { id: string; financial_year_code: string; category_code: InvoiceCategoryCode; sequence_number: number; invoice_number: string; invoice_id: string | null; status: 'issued' | 'cancelled' | 'void'; cancellation_reason: string | null; created_at: string; cancelled_at: string | null }
export type FinancialIntegrityCheck = { check_name: string; expected_value: number; actual_value: number; difference: number; status: 'ok' | 'needs_attention'; affected_records: unknown; recommended_correction: string }
export type WorkspaceSnapshot = { variants: Variant[]; invoices: Invoice[]; expenses: Expense[]; customers: Customer[]; controls: RecordControl[]; sequenceEvents: SequenceEvent[]; categories: InventoryCategory[] }
export type CatalogueVariantInput = {
  productId: string | null
  productName: string
  productCategory: InventoryCategory
  collectionName: string | null
  variantId: string | null
  variantName: string
  variantCategory: InventoryCategory
  sizeMl: number | null
  originalMrp: number | null
  sku: string | null
  reorderLevel: number
}

const client = (): SupabaseClient => {
  if (!supabase) throw new Error('Supabase is not configured.')
  return supabase
}

export function originalMrpPaise(variant: Pick<Variant, 'original_mrp'>): number | null {
  if (variant.original_mrp === null || variant.original_mrp === undefined || variant.original_mrp === '') return null
  const value = Number(variant.original_mrp)
  const paise = Math.round(value * 100)
  return Number.isFinite(value) && value > 0 && Number.isSafeInteger(paise) ? paise : null
}

export function isCatalogueItemVisible(variant: Variant, controls: RecordControl[]): boolean {
  const hidden = (type: string, id: string) => controls.some(control => control.record_type === type && control.record_id === id && control.visibility_status !== 'visible')
  return variant.is_active && Boolean(variant.products?.active) && !variant.products?.archived_at
    && !hidden('product', variant.product_id) && !hidden('product_variant', variant.id)
}

export const workspaceRepository = {
  async load(): Promise<WorkspaceSnapshot> {
    const db = client()
    const [variants, invoices, expenses, customers, controls, sequenceEvents, categories] = await Promise.all([
      db.from('product_variants').select('id,product_id,name,sku,category,variant_type,size_ml,original_mrp,mrp_paise,b2b_price_paise,d2c_price_paise,average_cost_paise,quantity_on_hand,reorder_level,is_active,products(id,name,category,collection_name,product_code,fragrance_code,description,active,archived_at)').order('name').limit(5000),
      db.from('invoices').select('id,invoice_number,invoice_category_code,financial_year_code,invoice_sequence_number,customer_id,customer_name,customer_phone,customer_email,customer_type,grand_total_paise,discount_total_paise,amount_paid_paise,payment_status,payment_method,invoice_date,actual_sale_date,payment_date,created_at,modified_at,cogs_paise,gross_profit_paise,status,cancelled_at,cancellation_reason,historical_entry,historical_inventory_method,inventory_applied,report_excluded').order('actual_sale_date', { ascending: false }).limit(5000),
      db.from('expenses').select('id,title,category,amount_paise,expense_date,vendor,payment_method,created_at').is('reversed_at', null).order('expense_date', { ascending: false }).limit(5000),
      db.from('customers').select('id,name,phone,email,created_at').is('archived_at', null).order('created_at', { ascending: false }).limit(5000),
      db.from('record_controls').select('id,record_type,record_id,visibility_status,report_excluded,hidden_at,hide_reason,restored_at,updated_at').limit(5000),
      db.from('invoice_sequence_events').select('id,financial_year_code,category_code,sequence_number,invoice_number,invoice_id,status,cancellation_reason,created_at,cancelled_at').order('financial_year_code', { ascending: false }).order('sequence_number').limit(5000),
      db.from('custom_categories').select('name').eq('category_type', 'product').eq('is_active', true).limit(100),
    ])
    const failed = [variants, invoices, expenses, customers, controls, sequenceEvents, categories].find(result => result.error)
    if (failed?.error) throw failed.error
    return {
      variants: (variants.data ?? []) as unknown as Variant[],
      invoices: (invoices.data ?? []) as unknown as Invoice[],
      expenses: (expenses.data ?? []) as unknown as Expense[],
      customers: (customers.data ?? []) as unknown as Customer[],
      controls: (controls.data ?? []) as unknown as RecordControl[],
      sequenceEvents: (sequenceEvents.data ?? []) as unknown as SequenceEvent[],
      categories: (categories.data ?? []).map(item => item.name as InventoryCategory),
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
  async setCatalogueVisibility(recordType: 'product' | 'product_variant', recordId: string, visibility: 'visible' | 'hidden' | 'archived', reason: string) {
    const { error } = await client().rpc('set_catalogue_visibility', { p_record_type: recordType, p_record_id: recordId, p_visibility: visibility, p_reason: reason })
    if (error) throw error
  },
  async purgeCatalogueProduct(productId: string, exactProductName: string) {
    const { data, error } = await client().rpc('purge_unused_catalogue_product', { p_product_id: productId, p_confirm_name: exactProductName })
    if (error) throw error
    return data as { deleted: boolean; product_id: string; product_name: string; variant_count: number }
  },
  async saveCatalogueVariant(input: CatalogueVariantInput) {
    const { data, error } = await client().rpc('save_catalogue_variant', {
      p_product_id: input.productId,
      p_product_name: input.productName,
      p_product_category: input.productCategory,
      p_collection_name: input.collectionName,
      p_variant_id: input.variantId,
      p_variant_name: input.variantName,
      p_variant_category: input.variantCategory,
      p_size_ml: input.sizeMl,
      p_original_mrp: input.originalMrp,
      p_sku: input.sku,
      p_reorder_level: input.reorderLevel,
    })
    if (error) throw error
    return data as { product_id: string; variant_id: string; product_name: string; variant_name: string; original_mrp: number | null }
  },
  async saveUnifiedCatalogueVariant(input: { productId: string | null; productName: string; description: string; fragranceCode: string; variantId: string | null; variantType: 'P' | 'O'; sizeMl: number; originalMrp: number | null; reorderLevel: number }) {
    const { data, error } = await client().rpc('save_unified_catalogue_variant', {
      p_product_id: input.productId,
      p_product_name: input.productName,
      p_description: input.description || null,
      p_fragrance_code: input.fragranceCode || null,
      p_variant_id: input.variantId,
      p_variant_type: input.variantType,
      p_size_ml: input.sizeMl,
      p_original_mrp: input.originalMrp,
      p_reorder_level: input.reorderLevel,
    })
    if (error) throw error
    return data as { product_id: string; variant_id: string; product_code: number; fragrance_code: string; sku: string }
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
  async adjustInventory(variantId: string, delta: number, reason: string, movementType: string, unitCostPaise: number) {
    const { error } = await client().rpc('adjust_inventory', { p_variant_id: variantId, p_delta: delta, p_reason: reason, p_movement_type: movementType, p_unit_cost_paise: unitCostPaise })
    if (error) throw error
  },
}

export const rawClient = client
