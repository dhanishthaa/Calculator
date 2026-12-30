import { useCallback, useEffect, useMemo, useState } from 'react'
import type { FormEvent, ReactNode } from 'react'
import { Activity, ArrowDownRight, ArrowUpRight, Boxes, CalendarDays, CircleDollarSign, Download, FileArchive, FileText, LayoutDashboard, LogOut, PackagePlus, ReceiptText, RefreshCw, Search, Settings2, ShieldCheck, ShoppingBag, Upload, Users, WalletCards } from 'lucide-react'
import type { Session } from '@supabase/supabase-js'
import { calculateInvoice, formatINR, inventoryValue, parsePercentBasisPoints, parseRupees, sumPaise, type DiscountKind } from './lib/money'
import { isSupabaseConfigured, supabase } from './lib/supabase'
import { isInvoiceReportable } from './lib/enterprise'
import { backupCounts, collectBackup, downloadJsonBackup, downloadXlsxBackup, downloadZipBackup, readBackupFile, type BackupPayload } from './lib/backup'
import { inventoryCategories } from './lib/catalogue'
import { invoiceCategories, isCatalogueItemVisible, originalMrpPaise, rawClient, workspaceRepository, type Customer, type Expense, type FinancialIntegrityCheck, type HistoricalInventoryMethod, type Invoice, type RecordControl, type SequenceEvent, type Variant } from './lib/repositories'

type Page = 'overview' | 'inventory' | 'billing' | 'sales' | 'calendar' | 'reports' | 'expenses' | 'customers' | 'settings'
type CartLine = { variant: Variant; quantity: number; discountKind: DiscountKind; discountValue: string }
type ActiveSession = { id: string; session_identifier: string; device_identifier: string | null; device_name: string | null; browser_name: string | null; operating_system: string | null; ip_address: string | null; location_metadata: Record<string, unknown>; created_at: string; last_active_at: string; expires_at: string; revoked_at: string | null; session_status: 'active' | 'expired' | 'revoked' }
const nav: Array<{ id: Page; label: string; icon: typeof LayoutDashboard }> = [
  { id: 'overview', label: 'Overview', icon: LayoutDashboard }, { id: 'inventory', label: 'Inventory', icon: Boxes }, { id: 'billing', label: 'Billing', icon: ReceiptText }, { id: 'sales', label: 'Sales ledger', icon: ShoppingBag }, { id: 'calendar', label: 'Financial calendar', icon: CalendarDays }, { id: 'reports', label: 'Reports', icon: FileText }, { id: 'expenses', label: 'Expenses', icon: WalletCards }, { id: 'customers', label: 'Customers', icon: Users }, { id: 'settings', label: 'Settings', icon: Settings2 },
]
const today = () => new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Kolkata' })
const humanDate = (date: string | null | undefined) => date ? new Intl.DateTimeFormat('en-IN', { dateStyle: 'medium', timeZone: 'Asia/Kolkata' }).format(new Date(`${date.slice(0, 10)}T12:00:00+05:30`)) : '—'
const dateLabel = (date: Date) => date.toISOString().slice(0, 10)
const controlFor = (controls: RecordControl[], id: string) => controls.find(control => control.record_type === 'invoice' && control.record_id === id)
const invoiceIsReportable = (invoice: Invoice, controls: RecordControl[]) => isInvoiceReportable(invoice, controlFor(controls, invoice.id))
const percentForRpc = (value: string) => { const basisPoints = parsePercentBasisPoints(value || '0'); return `${Math.floor(basisPoints / 100)}.${String(basisPoints % 100).padStart(2, '0')}` }
const getDeviceIdentifier = () => { const key = 'isth-device-identifier'; const existing = localStorage.getItem(key); if (existing) return existing; const value = crypto.randomUUID(); localStorage.setItem(key, value); return value }
const browserName = () => { const ua = navigator.userAgent; return ua.includes('Edg/') ? 'Edge' : ua.includes('Chrome/') ? 'Chrome' : ua.includes('Firefox/') ? 'Firefox' : ua.includes('Safari/') ? 'Safari' : 'Browser' }

export default function App() {
  const [session, setSession] = useState<Session | null>(null)
  const [authReady, setAuthReady] = useState(false)
  const [authorized, setAuthorized] = useState(false)
  const [role, setRole] = useState('')
  const [authError, setAuthError] = useState('')
  const [busy, setBusy] = useState(false)
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [page, setPage] = useState<Page>('overview')
  const [notice, setNotice] = useState('')
  const [search, setSearch] = useState('')
  const [snapshot, setSnapshot] = useState({ variants: [] as Variant[], invoices: [] as Invoice[], expenses: [] as Expense[], customers: [] as Customer[], controls: [] as RecordControl[], sequenceEvents: [] as SequenceEvent[], categories: inventoryCategories })
  const [loading, setLoading] = useState(false)
  const [refreshNonce, setRefreshNonce] = useState(0)

  useEffect(() => {
    if (!supabase) { setAuthReady(true); return }
    supabase.auth.getSession().then(({ data }) => { setSession(data.session); setAuthReady(true) })
    const { data: listener } = supabase.auth.onAuthStateChange((_event, next) => setSession(next))
    return () => listener.subscription.unsubscribe()
  }, [])
  useEffect(() => {
    let live = true
    if (!session || !supabase) { setAuthorized(false); return }
    const client = supabase
    const register = async () => {
      const result = await client.rpc('register_my_session', {
        p_device_identifier: getDeviceIdentifier(),
        p_device_name: navigator.platform || 'Browser device',
        p_browser_name: browserName(),
        p_operating_system: navigator.platform || 'Unknown',
        p_location_metadata: { timezone: Intl.DateTimeFormat().resolvedOptions().timeZone, locale: navigator.language },
      })
      if (result.error) throw result.error
      return client.rpc('get_my_workspace_role')
    }
    register().then(({ data, error }) => { if (!live) return; setRole(typeof data === 'string' ? data : ''); setAuthorized(Boolean(data) && !error); if (error) setNotice(error.message) }).catch(async error => { if (!live) return; setAuthorized(false); setAuthError(error instanceof Error ? error.message : 'This device could not be authorized.'); await client.auth.signOut({ scope: 'local' }); setSession(null) })
    return () => { live = false }
  }, [session])
  useEffect(() => {
    if (!session || !supabase) return
    const client = supabase
    const heartbeat = window.setInterval(() => { void client.rpc('touch_my_session').then(async ({ data, error }) => { if (error || data !== true) { await client.auth.signOut({ scope: 'local' }); setSession(null); setAuthError('This session is no longer active. Please sign in again.') } }) }, 60_000)
    return () => window.clearInterval(heartbeat)
  }, [session])
  const refresh = useCallback(async () => {
    if (!session || !authorized || !supabase) return
    setLoading(true); setNotice('')
    try { setSnapshot(await workspaceRepository.load()) } catch (error) { setNotice(error instanceof Error ? error.message : 'Could not load business data.') } finally { setLoading(false) }
  }, [session, authorized])
  useEffect(() => { void refresh() }, [refresh, refreshNonce])
  useEffect(() => {
    if (!session || !authorized || !supabase) return
    const channel = supabase.channel('isth-inventory-sync')
      .on('postgres_changes', { event: '*', schema: 'public', table: 'products' }, () => setRefreshNonce(value => value + 1))
      .on('postgres_changes', { event: '*', schema: 'public', table: 'product_variants' }, () => setRefreshNonce(value => value + 1))
      .on('postgres_changes', { event: '*', schema: 'public', table: 'custom_categories' }, () => setRefreshNonce(value => value + 1))
      .on('postgres_changes', { event: '*', schema: 'public', table: 'record_controls' }, () => setRefreshNonce(value => value + 1))
      .on('postgres_changes', { event: '*', schema: 'public', table: 'stock_movements' }, () => setRefreshNonce(value => value + 1))
      .subscribe()
    return () => { void supabase?.removeChannel(channel) }
  }, [session, authorized])
  const signIn = async (event: FormEvent) => { event.preventDefault(); if (!supabase) return; setBusy(true); setAuthError(''); const { error } = await supabase.auth.signInWithPassword({ email, password }); if (error) setAuthError('Sign-in failed. Check the email and password for this Supabase project.'); setBusy(false) }
  const navigate = (next: Page) => { setPage(next); setSearch(''); setNotice('') }

  if (!isSupabaseConfigured) return <SetupScreen />
  if (!authReady) return <div className="center-screen"><span className="spinner" />Connecting to ISTH workspace…</div>
  if (!session) return <main className="login-page"><div className="login-card"><Brand /><p className="eyebrow">OWNER WORKSPACE</p><h1>Welcome back</h1><p className="muted">Sign in with your ISTH Supabase account to continue.</p><form onSubmit={signIn} className="stack"><label>Email address<input type="email" autoComplete="username" required value={email} onChange={e => setEmail(e.target.value)} /></label><label>Password<input type="password" autoComplete="current-password" required value={password} onChange={e => setPassword(e.target.value)} /></label>{authError && <p className="error">{authError}</p>}<button className="primary" disabled={busy}>{busy ? 'Signing in…' : 'Sign in securely'}</button></form><p className="fine-print">Access is restricted by database-level ISTH role policies.</p></div></main>
  if (!authorized) return <main className="center-screen"><div className="notice-card"><Brand /><h1>Workspace access not configured</h1><p>{authError || 'Your account is signed in, but it is not mapped to an active ISTH role. An existing project administrator must grant access through the protected role table.'}</p><button className="secondary" onClick={() => void supabase?.auth.signOut({ scope: 'local' })}>Sign out</button></div></main>

  const common = { snapshot, refresh: async () => { setRefreshNonce(value => value + 1); await refresh() }, notice: setNotice, search, setSearch }
  return <div className="app-shell"><aside className="sidebar"><Brand /><div className="workspace-tag"><span className="status-dot" /> ISTH FRAGRANCE <small>BUSINESS WORKSPACE · {role.replaceAll('_', ' ').toUpperCase()}</small></div><nav>{nav.map(item => <button key={item.id} className={page === item.id ? 'nav-item active' : 'nav-item'} onClick={() => navigate(item.id)}><item.icon size={18} strokeWidth={1.8} /><span>{item.label}</span>{item.id === 'inventory' && snapshot.variants.some(v => v.quantity_on_hand <= v.reorder_level) && <span className="nav-alert" />}</button>)}</nav><div className="sidebar-bottom"><p className="muted tiny">Signed in as<br /><strong>{session.user.email}</strong></p><button className="logout" onClick={async () => { await supabase?.rpc('revoke_my_session', { p_session_identifier: null }); await supabase?.auth.signOut({ scope: 'local' }) }}><LogOut size={16} /> Sign out</button></div></aside><main className="main-area"><header className="topbar"><div><p className="eyebrow">ISTH FRAGRANCE · OPERATIONS</p><h1>{nav.find(item => item.id === page)?.label}</h1></div><div className="top-actions"><span className="date-pill">{humanDate(today())}</span><button className="icon-btn" onClick={() => void refresh()} aria-label="Refresh data"><RefreshCw size={17} className={loading ? 'spin' : ''} /></button></div></header>{notice && <div className="notice" role="status">{notice}<button onClick={() => setNotice('')} aria-label="Dismiss">×</button></div>}{page === 'overview' && <Overview {...common} />}{page === 'inventory' && <Inventory {...common} canManage={['owner','administrator','inventory_manager'].includes(role)} canPurge={role === 'owner' || role === 'administrator'} />}{page === 'billing' && <Billing {...common} />}{page === 'sales' && <Sales {...common} canControlRecords={['owner','administrator','accountant'].includes(role)} />}{page === 'calendar' && <FinancialCalendar {...common} />}{page === 'reports' && <Reports {...common} />}{page === 'expenses' && <Expenses {...common} canManageExpenses={['owner','administrator','accountant'].includes(role)} />}{page === 'customers' && <Customers {...common} />}{page === 'settings' && <Settings {...common} role={role} />}<footer className="app-footer"><span>ISTH · BUSINESS MANAGEMENT</span><span>Asia/Kolkata · INR · Audited PostgreSQL data</span></footer></main></div>
}

function Brand() { return <div className="brand-lockup"><img src={`${import.meta.env.BASE_URL}brand/isth-logo.svg`} alt="ISTH" /><span>BUSINESS<br />MANAGEMENT</span></div> }
function SetupScreen() { return <main className="center-screen"><div className="notice-card"><Brand /><h1>Connect Supabase</h1><p>Add <code>VITE_SUPABASE_URL</code> and <code>VITE_SUPABASE_ANON_KEY</code> to <code>.env.local</code>, then restart the dev server. Never use a service-role key in the browser.</p></div></main> }
function Empty({ text }: { text: string }) { return <div className="empty-state"><span className="empty-mark">—</span><p>{text}</p></div> }
function Table({ children }: { children: ReactNode }) { return <div className="table-wrap"><table>{children}</table></div> }
function Metric({ label, value, detail, icon: Icon, tone = '' }: { label: string; value: string; detail: string; icon: typeof Activity; tone?: string }) { return <div className="metric-card"><div className={`metric-icon ${tone}`}><Icon size={18} /></div><p>{label}</p><strong>{value}</strong><small>{detail}</small></div> }
function Intro({ title, text, action }: { title: string; text: string; action?: ReactNode }) { return <div className="section-intro"><div><h2>{title}</h2><p>{text}</p></div>{action}</div> }

function Overview({ snapshot }: { snapshot: AppProps['snapshot'] }) {
  const { invoices, expenses, variants } = snapshot
  const activeInvoices = invoices.filter(invoice => invoiceIsReportable(invoice, snapshot.controls))
  const sales = sumPaise(activeInvoices.map(invoice => invoice.grand_total_paise)); const cogs = sumPaise(activeInvoices.map(invoice => invoice.cogs_paise || 0)); const opEx = sumPaise(expenses.map(expense => expense.amount_paise)); const gross = sumPaise(activeInvoices.map(invoice => invoice.gross_profit_paise || (invoice.grand_total_paise - invoice.cogs_paise))); const inventory = sumPaise(variants.map(variant => inventoryValue(variant.quantity_on_hand, variant.average_cost_paise))); const lowStock = variants.filter(v => v.quantity_on_hand <= v.reorder_level).length
  const bars = [...activeInvoices].sort((a, b) => (a.actual_sale_date ?? a.invoice_date).localeCompare(b.actual_sale_date ?? b.invoice_date)).slice(-7); const max = Math.max(1, ...bars.map(invoice => invoice.grand_total_paise))
  return <><div className="welcome-row"><div><h2>Business at a glance</h2><p className="muted">Transaction-date totals exclude records explicitly excluded from reports. Cancelled records stay auditable.</p></div><span className="live-pill"><span className="status-dot" /> LIVE DATA</span></div><section className="metrics-grid"><Metric label="Net sales" value={formatINR(sales)} detail={`${activeInvoices.length} reportable invoices`} icon={CircleDollarSign} tone="amber" /><Metric label="Gross profit" value={formatINR(gross)} detail={`COGS ${formatINR(cogs)}`} icon={ArrowUpRight} tone="green" /><Metric label="Net operating result" value={formatINR(gross - opEx)} detail={`Expenses ${formatINR(opEx)}`} icon={ArrowDownRight} tone={gross - opEx < 0 ? 'red' : 'green'} /><Metric label="Inventory at cost" value={formatINR(inventory)} detail={`${variants.reduce((sum, v) => sum + v.quantity_on_hand, 0)} units on hand`} icon={Boxes} tone="blue" /><Metric label="Receivables" value={formatINR(sumPaise(activeInvoices.map(invoice => Math.max(0, invoice.grand_total_paise - invoice.amount_paid_paise))))} detail="Finalized bills less payments" icon={WalletCards} tone="amber" /><Metric label="Reorder attention" value={String(lowStock)} detail="At or below threshold" icon={PackagePlus} tone={lowStock ? 'red' : 'green'} /></section><section className="dashboard-grid"><div className="panel"><div className="panel-head"><div><h3>Sales by transaction date</h3><p>Latest seven reportable invoices</p></div><FileText size={18} /></div>{bars.length ? <div className="sales-bars">{bars.map(invoice => <div className="sale-bar-row" key={invoice.id}><span>{humanDate(invoice.actual_sale_date ?? invoice.invoice_date)}</span><div className="bar-track"><i style={{ width: `${Math.max(3, invoice.grand_total_paise / max * 100)}%` }} /></div><b>{formatINR(invoice.grand_total_paise)}</b></div>)}</div> : <Empty text="No finalized invoices yet." />}</div><div className="panel"><div className="panel-head"><div><h3>Stock watch</h3><p>Variants at or below reorder level</p></div><Boxes size={18} /></div>{variants.filter(v => v.quantity_on_hand <= v.reorder_level).slice(0, 6).map(v => <div className="watch-row" key={v.id}><div><b>{v.products?.name ?? 'Product'} · {v.name}</b><small>{v.sku || 'No SKU'}</small></div><span className="stock-low">{v.quantity_on_hand} left</span></div>)}{!lowStock && <Empty text="No low-stock variants." />}</div></section></>
}

type AppProps = { snapshot: { variants: Variant[]; invoices: Invoice[]; expenses: Expense[]; customers: Customer[]; controls: RecordControl[]; sequenceEvents: SequenceEvent[]; categories: string[] }; refresh: () => Promise<void>; notice: (message: string) => void; search: string; setSearch: (value: string) => void }

function Inventory({ snapshot, refresh, notice, search, setSearch, canManage, canPurge }: AppProps & { canManage: boolean; canPurge: boolean }) {
  const emptyForm = { productId: null as string | null, variantId: null as string | null, productName: '', productCategory: 'PERFUME' as (typeof inventoryCategories)[number], collectionName: '', variantName: '', variantCategory: 'PERFUME' as (typeof inventoryCategories)[number], sizeMl: '', originalMrp: '', sku: '', reorderLevel: '0' }
  const [form, setForm] = useState(emptyForm)
  const [saving, setSaving] = useState(false)
  const [category, setCategory] = useState<(typeof inventoryCategories)[number]>('PERFUME')
  const [collection, setCollection] = useState('all')
  const [sizeFilter, setSizeFilter] = useState('all')
  const [statusFilter, setStatusFilter] = useState<'active' | 'hidden' | 'all'>('active')
  const [sortBy, setSortBy] = useState<'name' | 'price' | 'stock'>('name')
  const [lowStockOnly, setLowStockOnly] = useState(false)
  const [busyId, setBusyId] = useState('')
  const collections = [...new Set(snapshot.variants.filter(variant => variant.category === category).map(variant => variant.products?.collection_name).filter((value): value is string => Boolean(value)))].sort()
  const sizes = [...new Set(snapshot.variants.filter(variant => variant.category === category).map(variant => variant.size_ml === null ? 'Size not specified' : `${variant.size_ml} ml`))].sort()
  const filtered = snapshot.variants.filter(variant => {
    const visible = isCatalogueItemVisible(variant, snapshot.controls)
    const product = variant.products
    const matchesStatus = statusFilter === 'all' || (statusFilter === 'active' ? visible : !visible)
    const matchesCollection = collection === 'all' || product?.collection_name === collection
    const matchesSize = sizeFilter === 'all' || (sizeFilter === 'Size not specified' ? variant.size_ml === null : `${variant.size_ml} ml` === sizeFilter)
    const matchesLowStock = !lowStockOnly || variant.quantity_on_hand <= variant.reorder_level
    const matchesSearch = `${product?.name ?? ''} ${variant.name} ${variant.sku ?? ''} ${product?.collection_name ?? ''}`.toLowerCase().includes(search.toLowerCase())
    return variant.category === category && matchesStatus && matchesCollection && matchesSize && matchesLowStock && matchesSearch
  }).sort((a, b) => sortBy === 'stock' ? a.quantity_on_hand - b.quantity_on_hand : sortBy === 'price' ? (originalMrpPaise(a) ?? Number.MAX_SAFE_INTEGER) - (originalMrpPaise(b) ?? Number.MAX_SAFE_INTEGER) : `${a.products?.name ?? ''} ${a.name}`.localeCompare(`${b.products?.name ?? ''} ${b.name}`))

  const edit = (variant: Variant) => setForm({
    productId: variant.product_id, variantId: variant.id, productName: variant.products?.name ?? '',
    productCategory: variant.products?.category ?? variant.category, collectionName: variant.products?.collection_name ?? '',
    variantName: variant.name, variantCategory: variant.category, sizeMl: variant.size_ml === null ? '' : String(variant.size_ml),
    originalMrp: variant.original_mrp === null ? '' : String(variant.original_mrp), sku: variant.sku ?? '', reorderLevel: String(variant.reorder_level),
  })
  const addVariant = (variant: Variant) => setForm({ ...emptyForm, productId: variant.product_id, productName: variant.products?.name ?? '', productCategory: variant.products?.category ?? variant.category, collectionName: variant.products?.collection_name ?? '', variantCategory: variant.category })
  const save = async (event: FormEvent) => {
    event.preventDefault()
    setSaving(true)
    try {
      const pricePaise = form.originalMrp.trim() ? parseRupees(form.originalMrp) : null
      const priceRupees = pricePaise === null ? null : pricePaise / 100
      const size = form.sizeMl.trim() ? Number(form.sizeMl) : null
      if (size !== null && (!Number.isFinite(size) || size <= 0)) throw new Error('Variant size must be a positive number of millilitres.')
      if (Number(form.reorderLevel) < 0 || !Number.isInteger(Number(form.reorderLevel))) throw new Error('Stock threshold must be a non-negative whole number.')
      const result = await workspaceRepository.saveCatalogueVariant({
        productId: form.productId, productName: form.productName.trim(), productCategory: form.productCategory,
        collectionName: form.collectionName.trim() || null, variantId: form.variantId, variantName: form.variantName.trim(),
        variantCategory: form.variantCategory, sizeMl: size, originalMrp: priceRupees, sku: form.sku.trim() || null,
        reorderLevel: Number(form.reorderLevel),
      })
      setForm(emptyForm)
      notice(`Supabase saved ${result.product_name} · ${result.variant_name}.`)
      await refresh()
    } catch (error) { notice(error instanceof Error ? error.message : 'Catalogue save failed; no successful change was reported.') }
    finally { setSaving(false) }
  }
  const stock = async (variant: Variant) => {
    const quantity = window.prompt(`Stock adjustment for ${variant.products?.name ?? ''} ${variant.name}. Use a negative number to reduce.`)
    if (!quantity) return
    const delta = Number(quantity)
    if (!Number.isSafeInteger(delta) || !delta) { notice('Enter a non-zero whole number.'); return }
    const reason = window.prompt('Reason for this stock movement:')
    if (!reason?.trim()) { notice('A reason is required.'); return }
    let cost = 0
    if (delta > 0) {
      const entered = window.prompt('Unit cost in INR (blank keeps current average):') ?? ''
      if (entered) { try { cost = parseRupees(entered) } catch (error) { notice(error instanceof Error ? error.message : 'Invalid cost.'); return } }
    }
    try { await workspaceRepository.adjustInventory(variant.id, delta, reason.trim(), delta > 0 ? 'opening_stock' : 'adjustment', cost); notice('Supabase confirmed the audited stock movement.'); await refresh() }
    catch (error) { notice(error instanceof Error ? error.message : 'Stock adjustment failed; no success was reported.') }
  }
  const toggleVisibility = async (variant: Variant) => {
    const productControl = snapshot.controls.find(control => control.record_type === 'product' && control.record_id === variant.product_id)
    const variantControl = snapshot.controls.find(control => control.record_type === 'product_variant' && control.record_id === variant.id)
    const recordType = productControl ? 'product' : variantControl ? 'product_variant' : 'product'
    const recordId = recordType === 'product' ? variant.product_id : variant.id
    const hidden = !isCatalogueItemVisible(variant, snapshot.controls)
    const reason = window.prompt(`${hidden ? 'Restore' : 'Hide'} ${variant.products?.name ?? 'product'}${hidden ? '' : ' from inventory and billing'}; enter a reason:`)
    if (!reason?.trim()) return
    setBusyId(variant.id)
    try { await workspaceRepository.setCatalogueVisibility(recordType, recordId, hidden ? 'visible' : 'hidden', reason.trim()); notice(hidden ? 'Product restored in Supabase.' : 'Product hidden in Supabase; the database record was retained.'); await refresh() }
    catch (error) { notice(error instanceof Error ? error.message : 'Visibility update failed; no success was reported.') }
    finally { setBusyId('') }
  }
  const purge = async (variant: Variant) => {
    const name = variant.products?.name ?? 'Product'
    if (!window.confirm(`Permanently delete ${name} and its variants from Supabase? This is permitted only when every variant has zero stock and no invoice, purchase, movement, or cost history. Historical financial records are never deleted.`)) return
    const confirmation = window.prompt(`Type the exact product name to confirm deletion:\n${name}`)
    if (confirmation === null) return
    try { const result = await workspaceRepository.purgeCatalogueProduct(variant.product_id, confirmation); if (!result.deleted) throw new Error('The database did not confirm deletion.'); notice(`Supabase confirmed deletion of ${result.product_name} and ${result.variant_count} variants.`); await refresh() }
    catch (error) { notice(error instanceof Error ? error.message : 'Permanent deletion failed; the original record was retained.') }
  }

  return <>
    <Intro title="Inventory catalogue" text="Live Supabase records; original MRP is immutable during billing, discounts are recorded separately." action={<div className="search-box"><Search size={16} /><input placeholder="Search product, variant, SKU or collection" value={search} onChange={event => setSearch(event.target.value)} /></div>} />
    <div className="inventory-tabs" role="tablist" aria-label="Inventory category">
      {inventoryCategories.map(item => <button key={item} type="button" role="tab" aria-selected={category === item} className={category === item ? 'selected' : ''} onClick={() => { setCategory(item); setCollection('all'); setSizeFilter('all'); setForm({ ...emptyForm, productCategory: item, variantCategory: item }) }}>{item}</button>)}
    </div>
    <div className="inventory-filters">
      <label>Collection<select value={collection} onChange={event => setCollection(event.target.value)}><option value="all">All collections</option>{collections.map(item => <option key={item}>{item}</option>)}</select></label>
      <label>Variant<select value={sizeFilter} onChange={event => setSizeFilter(event.target.value)}><option value="all">All variants</option>{sizes.map(item => <option key={item}>{item}</option>)}</select></label>
      <label>Display<select value={statusFilter} onChange={event => setStatusFilter(event.target.value as typeof statusFilter)}><option value="active">Active</option><option value="hidden">Hidden</option><option value="all">All</option></select></label>
      <label>Sort by<select value={sortBy} onChange={event => setSortBy(event.target.value as typeof sortBy)}><option value="name">Product name</option><option value="price">Original MRP</option><option value="stock">Stock quantity</option></select></label>
      <label className="inventory-check"><input type="checkbox" checked={lowStockOnly} onChange={event => setLowStockOnly(event.target.checked)} /> Low stock only</label>
    </div>
    <div className="panel table-panel"><Table><thead><tr><th>Product / variant</th><th>Collection</th><th>SKU</th><th>Original MRP</th><th>Available stock</th><th>Threshold</th><th>Status</th><th>Actions</th></tr></thead><tbody>
      {filtered.map(variant => {
        const visible = isCatalogueItemVisible(variant, snapshot.controls)
        const price = originalMrpPaise(variant)
        return <tr key={variant.id}>
          <td><b>{variant.products?.name ?? '—'}</b><small className="cell-sub">{variant.category} · {variant.name}{variant.size_ml ? ` · ${variant.size_ml} ml` : ''}</small></td>
          <td>{variant.products?.collection_name ?? '—'}</td><td>{variant.sku || '—'}</td>
          <td>{price === null ? <span className="status-badge hidden">Price Not Configured</span> : formatINR(price)}</td>
          <td><span className={variant.quantity_on_hand <= variant.reorder_level ? 'stock-low' : 'stock-ok'}>{variant.quantity_on_hand}</span></td><td>{variant.reorder_level}</td>
          <td><span className={`status-badge ${visible ? 'issued' : 'hidden'}`}>{visible ? 'Active' : 'Hidden'}</span></td>
          <td className="row-actions">{canManage && <><button className="small-btn" onClick={() => edit(variant)}>Edit</button><button className="small-btn" onClick={() => addVariant(variant)}>Add variant</button><button className="small-btn" onClick={() => void stock(variant)}>Update stock</button><button className="small-btn" disabled={busyId === variant.id} onClick={() => void toggleVisibility(variant)}>{visible ? 'Hide product' : 'Restore'}</button></>}{canPurge && <button className="small-btn danger-btn" onClick={() => void purge(variant)}>Permanent delete</button>}</td>
        </tr>
      })}
    </tbody></Table>{!filtered.length && <Empty text={category === 'OIL' ? 'No oil products yet. Add oil products and original MRPs when available.' : 'No products match these catalogue filters.'} />}</div>
    <div className="panel form-panel"><div className="panel-head"><div><h3>{form.variantId ? 'Edit product variant' : form.productId ? 'Add a product variant' : 'Add a product'}</h3><p>Every save is confirmed by Supabase. New items start at zero stock; use the audited stock action to record quantities.</p></div><PackagePlus size={18} /></div>
      <form className="form-grid catalogue-form" onSubmit={save}>
        <label>Product name<input required maxLength={180} value={form.productName} onChange={event => setForm({ ...form, productName: event.target.value })} /></label>
        <label>Product category<select value={form.productCategory} onChange={event => setForm({ ...form, productCategory: event.target.value as typeof form.productCategory })}>{inventoryCategories.map(item => <option key={item}>{item}</option>)}</select></label>
        <label>Collection<input maxLength={120} placeholder="e.g. NEW 26 COLLECTION" value={form.collectionName} onChange={event => setForm({ ...form, collectionName: event.target.value })} /></label>
        <label>Variant name<input required maxLength={100} placeholder="e.g. 10 ml" value={form.variantName} onChange={event => setForm({ ...form, variantName: event.target.value })} /></label>
        <label>Variant category<select value={form.variantCategory} onChange={event => setForm({ ...form, variantCategory: event.target.value as typeof form.variantCategory })}>{inventoryCategories.map(item => <option key={item}>{item}</option>)}</select></label>
        <label>Size (ml)<input inputMode="decimal" placeholder="Leave blank when not specified" value={form.sizeMl} onChange={event => setForm({ ...form, sizeMl: event.target.value })} /></label>
        <label>Original MRP (₹)<input inputMode="decimal" placeholder="Leave blank until confirmed" value={form.originalMrp} onChange={event => setForm({ ...form, originalMrp: event.target.value })} /></label>
        <label>SKU<input maxLength={120} value={form.sku} onChange={event => setForm({ ...form, sku: event.target.value })} /></label>
        <label>Low-stock threshold<input type="number" min="0" step="1" value={form.reorderLevel} onChange={event => setForm({ ...form, reorderLevel: event.target.value })} /></label>
        <div className="catalogue-form-actions"><button className="primary" disabled={saving || !canManage}>{saving ? 'Saving to Supabase…' : canManage ? 'Save catalogue record' : 'Inventory role required'}</button>{form.variantId && <button type="button" className="secondary" onClick={() => setForm(emptyForm)}>Cancel edit</button>}</div>
      </form>
      {!canManage && <p className="helper">Only authorized owners, administrators, and inventory managers can manage catalogue records.</p>}
    </div>
  </>
}

function Billing({ snapshot, refresh, notice }: AppProps) {
  const [kind, setKind] = useState<'D2C' | 'B2B'>('D2C'); const [category, setCategory] = useState('RT'); const [saleDate, setSaleDate] = useState(today()); const [historicalMethod, setHistoricalMethod] = useState<HistoricalInventoryMethod>('apply_current'); const [cart, setCart] = useState<CartLine[]>([]); const [customer, setCustomer] = useState({ name: '', phone: '', email: '' }); const [discountKind, setDiscountKind] = useState<DiscountKind>('none'); const [discountValue, setDiscountValue] = useState(''); const [paymentMethod, setPaymentMethod] = useState('UPI'); const [paid, setPaid] = useState(''); const [saving, setSaving] = useState(false); const [lastInvoice, setLastInvoice] = useState(''); const [idempotencyKey, setIdempotencyKey] = useState(() => crypto.randomUUID())
  useEffect(() => { setCart(current => current.map(line => { const refreshed = snapshot.variants.find(variant => variant.id === line.variant.id); return refreshed ? { ...line, variant: refreshed } : line }).filter(line => isCatalogueItemVisible(line.variant, snapshot.controls) && originalMrpPaise(line.variant) !== null)) }, [snapshot.variants, snapshot.controls])
  const totals = useMemo(() => { try { const calculation = calculateInvoice(cart.map(line => ({ unitPricePaise: originalMrpPaise(line.variant) ?? 0, quantity: line.quantity, discountKind: line.discountKind, discountValue: line.discountKind === 'fixed' ? line.discountValue || '0' : line.discountValue || '0' })), discountKind, discountKind === 'fixed' ? discountValue || '0' : discountValue || '0'); return { gross: calculation.grossSubtotalPaise, lineDiscounts: calculation.lineDiscountsPaise, afterLines: calculation.netLineTotalsPaise, orderDiscount: calculation.orderDiscountPaise, total: calculation.amountDuePaise, discountTotal: calculation.totalDiscountPaise, allocations: calculation.orderDiscountAllocationsPaise, error: '' } } catch (error) { return { gross: 0, lineDiscounts: cart.map(() => 0), afterLines: [], orderDiscount: 0, total: 0, discountTotal: 0, allocations: [], error: error instanceof Error ? error.message : 'Check discount values.' } } }, [cart, kind, discountKind, discountValue])
  const add = (variant: Variant) => { const price = originalMrpPaise(variant); if (!isCatalogueItemVisible(variant, snapshot.controls)) { notice('This catalogue item is hidden or inactive.'); return } if (price == null) { notice('Original MRP has not been set; this product cannot be billed.'); return } setCart(previous => { const found = previous.find(line => line.variant.id === variant.id); return found ? previous.map(line => line.variant.id === variant.id ? { ...line, quantity: line.quantity + 1 } : line) : [...previous, { variant, quantity: 1, discountKind: 'none', discountValue: '' }] }) }
  const finalize = async (event: FormEvent) => { event.preventDefault(); setSaving(true); setLastInvoice(''); try { if (!cart.length) throw new Error('Add at least one product.'); if (totals.error) throw new Error(totals.error); if (cart.some(line => line.quantity > line.variant.quantity_on_hand)) throw new Error('A cart quantity exceeds current stock. Refresh inventory and adjust the quantity.'); const amountPaid = paid.trim() ? parseRupees(paid) : 0; if (amountPaid > totals.total) throw new Error('Payment cannot exceed the invoice total.'); const id = await workspaceRepository.finalizeInvoice({ customer_type: kind, customer_name: customer.name, customer_phone: customer.phone, customer_email: customer.email, payment_method: paymentMethod, amount_paid_paise: amountPaid, order_discount_paise: totals.orderDiscount, invoice_category_code: category, actual_sale_date: saleDate, historical_inventory_method: historicalMethod, lines: cart.map(line => ({ variant_id: line.variant.id, quantity: line.quantity, discount_type: line.discountKind, discount_value: line.discountKind === 'fixed' ? parseRupees(line.discountValue || '0') : percentForRpc(line.discountValue || '0') })) }, idempotencyKey); setLastInvoice(id); setIdempotencyKey(crypto.randomUUID()); setCart([]); setCustomer({ name: '', phone: '', email: '' }); setPaid(''); setDiscountKind('none'); setDiscountValue(''); notice('Invoice finalized by the database; its sequence, stock, payment, and line totals were committed together.'); await refresh() } catch (error) { notice(error instanceof Error ? error.message : 'Could not finalize invoice. Retry will use the same idempotency key.') } finally { setSaving(false) } }
  return <><Intro title="Create invoice" text="Choose the actual transaction date. Historical entries keep creation and transaction dates separate." action={<div className="channel-switch"><button type="button" className={kind === 'D2C' ? 'selected' : ''} onClick={() => setKind('D2C')}>Individual</button><button type="button" className={kind === 'B2B' ? 'selected' : ''} onClick={() => setKind('B2B')}>Business</button></div>} />{lastInvoice && <div className="success-banner"><b>Sale saved.</b> Invoice ID {lastInvoice}<span>Its human-readable number is assigned by the database sequence allocator.</span></div>}<div className="billing-grid"><section className="panel"><div className="panel-head"><div><h3>Catalogue</h3><p>{snapshot.variants.length} active variants</p></div><Search size={18} /></div><div className="catalogue-list">{snapshot.variants.filter(v => isCatalogueItemVisible(v, snapshot.controls)).map(v => { const price = originalMrpPaise(v); return <button className="catalogue-item" key={v.id} disabled={price == null || v.quantity_on_hand <= 0} onClick={() => add(v)}><span><b>{v.products?.name ?? 'Product'}</b><small>{v.name} · {v.sku ?? 'No SKU'} · {v.quantity_on_hand} in stock{price == null ? ' · unavailable: MRP not set' : ''}</small></span><strong>{price === null ? 'MRP not set' : formatINR(price)}</strong><span className="add-mark">+</span></button> })}</div></section><form className="panel invoice-panel" onSubmit={finalize}><div className="panel-head"><div><h3>Invoice details</h3><p>ISTH · {kind} pricing · database-issued number</p></div><ReceiptText size={18} /></div><div className="form-grid two"><label>Transaction date<input type="date" required value={saleDate} onChange={e => setSaleDate(e.target.value)} /><small className="helper">Creation time stays separate for audit.</small></label><label>Invoice category<select value={category} onChange={e => setCategory(e.target.value)}>{invoiceCategories.map(item => <option key={item.code} value={item.code}>{item.code} · {item.label}</option>)}</select></label><label>Customer name<input required value={customer.name} onChange={e => setCustomer({ ...customer, name: e.target.value })} /></label><label>Phone<input value={customer.phone} onChange={e => setCustomer({ ...customer, phone: e.target.value })} /></label><label>Email<input type="email" value={customer.email} onChange={e => setCustomer({ ...customer, email: e.target.value })} /></label><label>Payment method<select value={paymentMethod} onChange={e => setPaymentMethod(e.target.value)}>{['UPI', 'Cash', 'Bank transfer', 'Card', 'Other'].map(method => <option key={method}>{method}</option>)}</select></label>{saleDate < today() && <label>Historical inventory handling<select value={historicalMethod} onChange={e => setHistoricalMethod(e.target.value as HistoricalInventoryMethod)}><option value="apply_current">Apply to current stock (audited)</option><option value="record_only">Record sale; reconcile stock separately</option><option value="reconciled">Already reconciled historically</option></select></label>}</div><div className="cart-lines">{cart.map((line, index) => { return <div className="cart-line" key={line.variant.id}><div className="cart-title"><b>{line.variant.products?.name ?? 'Product'} · {line.variant.name}</b><button type="button" className="remove-link" onClick={() => setCart(cart.filter(item => item.variant.id !== line.variant.id))}>Remove</button></div><div className="cart-controls"><label>Qty<input type="number" min="1" max={line.variant.quantity_on_hand} value={line.quantity} onChange={e => setCart(cart.map(item => item.variant.id === line.variant.id ? { ...item, quantity: Math.max(1, Number(e.target.value)) } : item))} /></label><label>Discount<select value={line.discountKind} onChange={e => setCart(cart.map(item => item.variant.id === line.variant.id ? { ...item, discountKind: e.target.value as DiscountKind, discountValue: '' } : item))}><option value="none">None</option><option value="percent">Percent</option><option value="fixed">Fixed ₹</option></select></label>{line.discountKind !== 'none' && <label>{line.discountKind === 'percent' ? 'Discount %' : 'Discount ₹'}<input inputMode="decimal" value={line.discountValue} onChange={e => setCart(cart.map(item => item.variant.id === line.variant.id ? { ...item, discountValue: e.target.value } : item))} /></label>}<strong>{formatINR(totals.afterLines[index] ?? 0)}</strong></div></div> })}{!cart.length && <Empty text="Choose products from the catalogue to begin." />}</div><div className="totals-box"><div><span>Gross subtotal</span><b>{formatINR(totals.gross)}</b></div><div><span>Product discounts</span><b>− {formatINR(totals.discountTotal - totals.orderDiscount)}</b></div><div className="discount-control"><span>Bill discount</span><div><select value={discountKind} onChange={e => setDiscountKind(e.target.value as DiscountKind)}><option value="none">None</option><option value="percent">Percent</option><option value="fixed">Fixed ₹</option></select>{discountKind !== 'none' && <input placeholder={discountKind === 'percent' ? '%' : '₹'} inputMode="decimal" value={discountValue} onChange={e => setDiscountValue(e.target.value)} />}</div><b>− {formatINR(totals.orderDiscount)}</b></div>{totals.error && <small className="error">{totals.error}</small>}<div className="grand-total"><span>Amount due</span><b>{formatINR(totals.total)}</b></div><label className="paid-field">Amount collected now (₹)<input inputMode="decimal" placeholder="0.00 if unpaid" value={paid} onChange={e => setPaid(e.target.value)} /></label></div><button className="primary full" disabled={saving || !cart.length || Boolean(totals.error)}>{saving ? 'Finalizing securely…' : 'Finalize invoice & update records'}</button></form></div></>
}

function Sales({ snapshot, refresh, notice, search, setSearch, canControlRecords }: AppProps & { canControlRecords: boolean }) {
  const [showControlled, setShowControlled] = useState(false)
  const [busyId, setBusyId] = useState('')
  const filtered = snapshot.invoices.filter(invoice => {
    const control = controlFor(snapshot.controls, invoice.id)
    const controlled = control?.visibility_status === 'hidden' || control?.visibility_status === 'archived'
    return (showControlled ? controlled : !controlled) && `${invoice.invoice_number ?? ''} ${invoice.customer_name} ${invoice.customer_phone ?? ''}`.toLowerCase().includes(search.toLowerCase())
  })
  const change = async (invoice: Invoice, visibility: 'visible' | 'hidden' | 'archived', excluded: boolean, action: string) => {
    const reason = window.prompt(`${action}

${invoice.invoice_number ?? invoice.id}
${invoice.customer_name} · ${formatINR(invoice.grand_total_paise)}

Enter the reason. This does not cancel, delete, refund, or alter the invoice value:`)
    if (!reason?.trim()) return
    setBusyId(invoice.id)
    try {
      await workspaceRepository.setVisibility(invoice.id, visibility, excluded, reason.trim())
      notice(visibility === 'hidden' ? 'Invoice hidden from the default listing; it remains in eligible financial reports.' : visibility === 'archived' ? 'Invoice archived from normal listings. Its database record remains intact.' : excluded ? 'Invoice excluded from ordinary report calculations; the ledger record remains visible.' : 'Invoice restored to visible, included status.')
      await refresh()
    } catch (error) { notice(error instanceof Error ? error.message : 'Database control update failed; no success was reported.') }
    finally { setBusyId('') }
  }
  const cancel = async (invoice: Invoice) => {
    if (invoice.amount_paid_paise > 0) { notice('Cancellation is blocked because this invoice has recorded payments. Reconcile an authorized refund first; refunds are not implemented in this workspace.'); return }
    if (!window.confirm(`Cancel invoice ${invoice.invoice_number ?? invoice.id}?

Customer: ${invoice.customer_name}
Amount: ${formatINR(invoice.grand_total_paise)}

The issued number stays in the audit history and stock reversal is transactional. If a payment or accounting entry exists, cancellation will be blocked until an authorized refund/journal reversal is reconciled. Continue?`)) return
    const reason = window.prompt(`Cancellation reason for ${invoice.invoice_number ?? invoice.id}:`)
    if (!reason?.trim()) return
    setBusyId(invoice.id)
    try {
      await workspaceRepository.cancelInvoice(invoice.id, reason.trim())
      notice('Invoice cancellation completed in the database; stock return and sequence audit were committed together.')
      await refresh()
    } catch (error) { notice(error instanceof Error ? error.message : 'Cancellation failed; original invoice was retained.') }
    finally { setBusyId('') }
  }
  return <><Intro title="Sales ledger" text="Visibility, report exclusion, archive, cancellation, and permanent deletion are distinct controls. Finalized invoices are retained." action={<div className="ledger-actions"><button className="secondary" onClick={() => setShowControlled(!showControlled)}>{showControlled ? 'Show active ledger' : 'Hidden & archived'}</button><div className="search-box"><Search size={16} /><input placeholder="Search invoice or customer" value={search} onChange={e => setSearch(e.target.value)} /></div></div>} /><div className="panel table-panel"><Table><thead><tr><th>Invoice</th><th>Transaction date</th><th>Category / FY</th><th>Customer</th><th>Payment</th><th>Total</th><th>Status</th><th>Controls</th></tr></thead><tbody>{filtered.map(invoice => { const control = controlFor(snapshot.controls, invoice.id); const hidden = control?.visibility_status === 'hidden'; const archived = control?.visibility_status === 'archived'; const excluded = Boolean(control?.report_excluded || invoice.report_excluded); return <tr key={invoice.id}><td><b>{invoice.invoice_number ?? invoice.id.slice(0, 8)}</b><small className="cell-sub">Created {humanDate(invoice.created_at)}</small></td><td>{humanDate(invoice.actual_sale_date ?? invoice.invoice_date)}{invoice.historical_entry && <small className="cell-sub historical">Historical entry</small>}</td><td>{invoice.invoice_category_code} · {invoice.financial_year_code ?? '—'}</td><td>{invoice.customer_name}<small className="cell-sub">{invoice.customer_phone ?? ''}</small></td><td>{formatINR(invoice.amount_paid_paise)}<small className="cell-sub">{invoice.payment_status}</small></td><td><b>{formatINR(invoice.grand_total_paise)}</b></td><td>{invoice.cancelled_at ? <span className="status-badge cancelled">Cancelled</span> : archived ? <span className="status-badge hidden">Archived</span> : hidden ? <span className="status-badge hidden">Hidden{excluded ? ' · excluded' : ''}</span> : excluded ? <span className="status-badge hidden">Excluded from reports</span> : <span className="status-badge issued">Issued</span>}</td><td className="row-actions">{!canControlRecords ? <span className="muted tiny">Restricted</span> : hidden || archived ? <button className="small-btn" disabled={busyId === invoice.id} onClick={() => void change(invoice, 'visible', false, 'Restore invoice')}>Restore</button> : <>{excluded && <button className="small-btn" disabled={busyId === invoice.id} onClick={() => void change(invoice, 'visible', false, 'Include invoice in reports')}>Include</button>}{!excluded && !invoice.cancelled_at && <button className="small-btn" disabled={busyId === invoice.id} onClick={() => void change(invoice, 'visible', true, 'Exclude invoice from reports')}>Exclude</button>}{!invoice.cancelled_at && !hidden && <><button className="small-btn" disabled={busyId === invoice.id} onClick={() => void change(invoice, 'hidden', excluded, 'Hide invoice')}>Hide</button><button className="small-btn" disabled={busyId === invoice.id} onClick={() => void change(invoice, 'archived', excluded, 'Archive invoice')}>Archive</button><button className="small-btn danger-btn" disabled={busyId === invoice.id} onClick={() => void cancel(invoice)}>Cancel</button></>}</>}</td></tr> })}</tbody></Table>{!filtered.length && <Empty text={showControlled ? 'No hidden or archived records.' : 'No matching invoices.'} />}</div></>
}
function FinancialCalendar({ snapshot }: { snapshot: AppProps['snapshot'] }) {
  const [cursor, setCursor] = useState(() => new Date()); const [selected, setSelected] = useState(today()); const year = cursor.getFullYear(); const month = cursor.getMonth(); const first = new Date(year, month, 1); const days = new Date(year, month + 1, 0).getDate(); const offset = first.getDay(); const cells = Array.from({ length: Math.ceil((offset + days) / 7) * 7 }, (_, index) => index - offset + 1); const events = snapshot.invoices.filter(i => invoiceIsReportable(i, snapshot.controls)).map(i => ({ date: i.actual_sale_date ?? i.invoice_date, label: `${i.invoice_number ?? 'Invoice'} · ${formatINR(i.grand_total_paise)}`, kind: 'sale' })).concat(snapshot.expenses.map(e => ({ date: e.expense_date, label: `${e.title} · ${formatINR(e.amount_paise)}`, kind: 'expense' }))); const selectedEvents = events.filter(event => event.date === selected)
  return <><Intro title="Financial calendar" text="Navigate by transaction date and distinguish sales entered retrospectively from the day they occurred." action={<div className="calendar-controls"><button className="secondary" onClick={() => setCursor(new Date(year, month - 1, 1))}>Previous</button><b>{new Intl.DateTimeFormat('en-IN', { month: 'long', year: 'numeric' }).format(cursor)}</b><button className="secondary" onClick={() => setCursor(new Date(year, month + 1, 1))}>Next</button></div>} /><div className="calendar-layout"><div className="panel calendar-grid"><div className="calendar-weekdays">{['Sun','Mon','Tue','Wed','Thu','Fri','Sat'].map(day => <span key={day}>{day}</span>)}</div><div className="calendar-cells">{cells.map(day => { const date = day > 0 && day <= days ? dateLabel(new Date(year, month, day)) : ''; const dayEvents = events.filter(event => event.date === date); return <button key={`${day}-${date}`} className={`calendar-cell ${date === selected ? 'selected' : ''} ${!date ? 'blank' : ''}`} disabled={!date} onClick={() => setSelected(date)}><b>{date ? day : ''}</b>{dayEvents.slice(0, 3).map(event => <i className={`event-dot ${event.kind}`} key={event.label} title={event.label} />)}</button> })}</div></div><div className="panel selected-day"><h3>{humanDate(selected)}</h3><p className="muted">{selectedEvents.length ? `${selectedEvents.length} transaction${selectedEvents.length === 1 ? '' : 's'} on this date` : 'No recorded transactions on this date.'}</p>{selectedEvents.map(event => <div className="event-row" key={event.label}><span className={`event-dot ${event.kind}`} /><div><b>{event.label}</b><small>{event.kind === 'sale' ? 'Sale / invoice' : 'Operating expense'}</small></div></div>)}</div></div></>
}

function Reports({ snapshot }: { snapshot: AppProps['snapshot'] }) {
  const [dateType, setDateType] = useState<'transaction' | 'creation' | 'payment'>('transaction')
  const [category, setCategory] = useState('all')
  const [fy, setFy] = useState('all')
  const [includeHidden, setIncludeHidden] = useState(true)
  const [includeExcluded, setIncludeExcluded] = useState(false)
  const [includeArchived, setIncludeArchived] = useState(false)
  const [includeCancelled, setIncludeCancelled] = useState(false)
  const [fromDate, setFromDate] = useState('')
  const [toDate, setToDate] = useState('')
  const years = [...new Set(snapshot.invoices.map(i => i.financial_year_code).filter(Boolean))] as string[]
  const matchesFilters = (invoice: Invoice) => {
    const control = controlFor(snapshot.controls, invoice.id)
    const hidden = control?.visibility_status === 'hidden'
    const archived = control?.visibility_status === 'archived'
    const excluded = Boolean(control?.report_excluded || invoice.report_excluded)
    const date = dateType === 'transaction' ? invoice.actual_sale_date ?? invoice.invoice_date : dateType === 'creation' ? invoice.created_at : invoice.payment_date
    const day = date?.slice(0, 10) ?? ''
    return (includeHidden || !hidden) && (includeArchived || !archived) && (includeCancelled || !invoice.cancelled_at) && (includeExcluded || !excluded) &&
      (category === 'all' || invoice.invoice_category_code === category) && (fy === 'all' || invoice.financial_year_code === fy) &&
      Boolean(day) && (!fromDate || day >= fromDate) && (!toDate || day <= toDate)
  }
  const rows = snapshot.invoices.filter(matchesFilters)
  const financialRows = rows.filter(invoice => invoiceIsReportable(invoice, snapshot.controls))
  const grossSales = sumPaise(financialRows.map(invoice => invoice.grand_total_paise))
  const discountTotal = sumPaise(financialRows.map(invoice => invoice.discount_total_paise))
  const cogsTotal = sumPaise(financialRows.map(invoice => invoice.cogs_paise || 0))
  const profitTotal = sumPaise(financialRows.map(invoice => invoice.gross_profit_paise || (invoice.grand_total_paise - invoice.cogs_paise)))
  return <><Intro title="Reports & invoice register" text="All ordinary financial totals use the same reportable-invoice rules as the dashboard. Hidden invoices remain included by default; archived, cancelled, and excluded records are opt-in for audit display." /><div className="report-filters panel"><label>Date basis<select value={dateType} onChange={e => setDateType(e.target.value as typeof dateType)}><option value="transaction">Transaction date</option><option value="creation">Record creation date</option><option value="payment">Payment date</option></select></label><label>From date<input type="date" value={fromDate} onChange={e => setFromDate(e.target.value)} /></label><label>To date<input type="date" value={toDate} onChange={e => setToDate(e.target.value)} /></label><label>Invoice category<select value={category} onChange={e => setCategory(e.target.value)}><option value="all">All categories</option>{invoiceCategories.map(item => <option key={item.code} value={item.code}>{item.code} · {item.label}</option>)}</select></label><label>Financial year<select value={fy} onChange={e => setFy(e.target.value)}><option value="all">All years</option>{years.map(value => <option key={value}>{value}</option>)}</select></label><label className="check-label"><input type="checkbox" checked={includeHidden} onChange={e => setIncludeHidden(e.target.checked)} /> Include hidden</label><label className="check-label"><input type="checkbox" checked={includeExcluded} onChange={e => setIncludeExcluded(e.target.checked)} /> Include excluded</label><label className="check-label"><input type="checkbox" checked={includeArchived} onChange={e => setIncludeArchived(e.target.checked)} /> Include archived</label><label className="check-label"><input type="checkbox" checked={includeCancelled} onChange={e => setIncludeCancelled(e.target.checked)} /> Include cancelled</label></div><section className="metrics-grid report-metrics"><Metric label="Reportable invoices" value={String(financialRows.length)} detail="After date, category, FY and visibility filters" icon={FileText} /><Metric label="Net sales" value={formatINR(grossSales)} detail="Source: finalized, non-cancelled invoices" icon={CircleDollarSign} tone="amber" /><Metric label="Discounts" value={formatINR(discountTotal)} detail="Persisted invoice discount totals" icon={ArrowDownRight} tone="blue" /><Metric label="COGS" value={formatINR(cogsTotal)} detail="Persisted cost snapshots" icon={Boxes} tone="blue" /><Metric label="Gross profit" value={formatINR(profitTotal)} detail="Sales less COGS" icon={ArrowUpRight} tone="green" /></section><div className="panel table-panel"><div className="panel-head"><div><h3>Invoice register</h3><p>{rows.length} records displayed · financial totals exclude audit-only rows marked cancelled, archived, or excluded</p></div><FileText size={18} /></div><Table><thead><tr><th>Invoice number</th><th>Category</th><th>Financial year</th><th>Invoice / transaction</th><th>Created</th><th>Customer</th><th>Total</th><th>Payment</th><th>Record status</th></tr></thead><tbody>{rows.map(invoice => { const control = controlFor(snapshot.controls, invoice.id); return <tr key={invoice.id}><td><b>{invoice.invoice_number ?? 'Legacy identifier'}</b></td><td>{invoice.invoice_category_code}</td><td>{invoice.financial_year_code ?? '—'}</td><td>{humanDate(invoice.invoice_date)}<small className="cell-sub">Sale {humanDate(invoice.actual_sale_date)}</small></td><td>{humanDate(invoice.created_at)}</td><td>{invoice.customer_name}</td><td>{formatINR(invoice.grand_total_paise)}</td><td>{invoice.payment_status}</td><td>{invoice.cancelled_at ? 'Cancelled' : control?.visibility_status === 'archived' ? 'Archived' : control?.visibility_status === 'hidden' ? 'Hidden' : (control?.report_excluded || invoice.report_excluded) ? 'Excluded' : 'Issued'}</td></tr> })}</tbody></Table>{!rows.length && <Empty text="No invoices match the selected report filters." />}</div><div className="panel table-panel sequence-panel"><div className="panel-head"><div><h3>Invoice sequence audit</h3><p>Every allocated number, including cancelled numbers.</p></div><ShieldCheck size={18} /></div><Table><thead><tr><th>Number</th><th>FY</th><th>Category</th><th>Status</th><th>Cancellation reason</th></tr></thead><tbody>{snapshot.sequenceEvents.map(event => <tr key={event.id}><td><b>{event.invoice_number}</b></td><td>{event.financial_year_code}</td><td>{event.category_code}</td><td>{event.status}</td><td>{event.cancellation_reason || '—'}</td></tr>)}</tbody></Table>{!snapshot.sequenceEvents.length && <Empty text="New database-issued invoice numbers will appear here." />}</div></>
}
function Expenses({ snapshot, refresh, notice, canManageExpenses }: AppProps & { canManageExpenses: boolean }) { const [form, setForm] = useState({ title: '', category: 'Marketing', amount: '', date: today(), vendor: '', method: 'UPI' }); const add = async (event: FormEvent) => { event.preventDefault(); if (!canManageExpenses) { notice('Accountant or administrator access is required to record expenses.'); return } try { await workspaceRepository.addExpense({ title: form.title, category: form.category, amount_paise: parseRupees(form.amount), expense_date: form.date, vendor: form.vendor || null, payment_method: form.method, created_by: (await supabase?.auth.getUser())?.data.user?.id ?? '' }); setForm({ ...form, title: '', amount: '', vendor: '' }); notice('Expense saved.'); await refresh() } catch (error) { notice(error instanceof Error ? error.message : 'Could not save expense.') } }; return <><Intro title="Business expenses" text="Operating expenses use their own transaction date and remain separate from inventory purchases." /><div className="panel form-panel"><div className="panel-head"><div><h3>Record expense</h3><p>Saved through the centralized repository layer.</p></div><WalletCards size={18} /></div><form className="form-grid" onSubmit={add}><label>Expense title<input required value={form.title} onChange={e => setForm({ ...form, title: e.target.value })} /></label><label>Category<select value={form.category} onChange={e => setForm({ ...form, category: e.target.value })}>{['Raw materials','Packaging','Shipping','Courier','Marketing','Advertising','Rent','Utilities','Software','Salaries','Travel','Office supplies','Miscellaneous'].map(x => <option key={x}>{x}</option>)}</select></label><label>Amount (₹)<input required inputMode="decimal" value={form.amount} onChange={e => setForm({ ...form, amount: e.target.value })} /></label><label>Transaction date<input type="date" required value={form.date} onChange={e => setForm({ ...form, date: e.target.value })} /></label><label>Vendor / recipient<input value={form.vendor} onChange={e => setForm({ ...form, vendor: e.target.value })} /></label><label>Payment method<select value={form.method} onChange={e => setForm({ ...form, method: e.target.value })}>{['UPI','Cash','Bank transfer','Card','Other'].map(x => <option key={x}>{x}</option>)}</select></label><button className="primary form-submit" disabled={!canManageExpenses}>{canManageExpenses ? 'Save expense' : 'Accountant role required'}</button></form>{!canManageExpenses && <p className="helper">Only owners, administrators, and accountants can record expenses.</p>}</div><div className="panel table-panel"><Table><thead><tr><th>Date</th><th>Expense</th><th>Category</th><th>Vendor</th><th>Method</th><th>Amount</th></tr></thead><tbody>{snapshot.expenses.slice(0, 100).map(expense => <tr key={expense.id}><td>{humanDate(expense.expense_date)}</td><td>{expense.title}</td><td>{expense.category}</td><td>{expense.vendor || '—'}</td><td>{expense.payment_method}</td><td><b>{formatINR(expense.amount_paise)}</b></td></tr>)}</tbody></Table>{!snapshot.expenses.length && <Empty text="No expenses recorded." />}</div></> }
function Customers({ snapshot, search, setSearch }: AppProps) { const filtered = snapshot.customers.filter(c => `${c.name} ${c.phone ?? ''} ${c.email ?? ''}`.toLowerCase().includes(search.toLowerCase())); return <><Intro title="Customer records" text="Customer profiles are retained independently from invoices for portable relationships." action={<div className="search-box"><Search size={16} /><input placeholder="Search customers" value={search} onChange={e => setSearch(e.target.value)} /></div>} /><div className="panel table-panel"><Table><thead><tr><th>Customer</th><th>Phone</th><th>Email</th><th>Purchases</th><th>Lifetime spend</th><th>Last sale</th></tr></thead><tbody>{filtered.map(customer => { const sales = snapshot.invoices.filter(invoice => (invoice.customer_id === customer.id || (!invoice.customer_id && Boolean(customer.phone) && invoice.customer_phone === customer.phone)) && invoiceIsReportable(invoice, snapshot.controls)); return <tr key={customer.id}><td><b>{customer.name}</b></td><td>{customer.phone || '—'}</td><td>{customer.email || '—'}</td><td>{sales.length}</td><td>{formatINR(sumPaise(sales.map(invoice => invoice.grand_total_paise)))}</td><td>{sales[0] ? humanDate(sales[0].actual_sale_date ?? sales[0].invoice_date) : '—'}</td></tr> })}</tbody></Table>{!filtered.length && <Empty text="No matching customers." />}</div></> }

function ActiveSessionsPanel({ notice }: { notice: (message: string) => void }) {
  const [sessions, setSessions] = useState<ActiveSession[]>([])
  const [loading, setLoading] = useState(true)
  const [busy, setBusy] = useState(false)
  const load = useCallback(async () => {
    if (!supabase) return
    setLoading(true)
    const { data, error } = await supabase.from('user_active_sessions').select('id,session_identifier,device_identifier,device_name,browser_name,operating_system,ip_address,location_metadata,created_at,last_active_at,expires_at,revoked_at,session_status').order('last_active_at', { ascending: false }).limit(20)
    if (error) notice(error.message)
    else setSessions((data ?? []) as ActiveSession[])
    setLoading(false)
  }, [notice])
  useEffect(() => { void load() }, [load])
  const revoke = async (sessionIdentifier: string) => { if (!supabase) return; setBusy(true); const { error } = await supabase.rpc('revoke_my_session', { p_session_identifier: sessionIdentifier }); if (error) notice(error.message); else notice('The selected session was revoked.'); await load(); setBusy(false) }
  const revokeOthers = async () => { if (!supabase || !window.confirm('Log out all other devices? Your current device will remain active.')) return; setBusy(true); const { error } = await supabase.rpc('revoke_other_sessions'); if (error) notice(error.message); else notice('All other device sessions were revoked.'); await load(); setBusy(false) }
  const formatSessionDate = (value: string) => new Intl.DateTimeFormat('en-IN', { dateStyle: 'medium', timeStyle: 'short', timeZone: 'Asia/Kolkata' }).format(new Date(value))
  return <section className="panel settings-card full-width"><div className="panel-head"><div><p className="eyebrow">SECURITY</p><h3>Active Sessions</h3><p>Up to three independently authenticated devices may use this account. No authentication tokens are displayed.</p></div><ShieldCheck size={18} /></div><div className="settings-list"><div><span>Maximum allowed sessions</span><b>3</b></div><div><span>Current active sessions</span><b>{sessions.filter(item => item.session_status === 'active' && !item.revoked_at).length} / 3</b></div></div><div className="table-panel"><Table><thead><tr><th>Device</th><th>Browser / OS</th><th>IP</th><th>Location</th><th>Login time</th><th>Last active</th><th>Status</th><th /></tr></thead><tbody>{sessions.map(item => <tr key={item.id}><td><b>{item.device_name || 'Unknown device'}</b></td><td>{item.browser_name || '—'} · {item.operating_system || '—'}</td><td>{item.ip_address || 'Unavailable'}</td><td>{String(item.location_metadata?.timezone || 'Unavailable')}</td><td>{formatSessionDate(item.created_at)}</td><td>{formatSessionDate(item.last_active_at)}</td><td><span className={`status-badge ${item.session_status === 'active' ? 'issued' : 'hidden'}`}>{item.session_status}</span></td><td>{item.session_status === 'active' && <button className="small-btn danger-btn" disabled={busy} onClick={() => void revoke(item.session_identifier)}>Log out this device</button>}</td></tr>)}</tbody></Table>{loading && <p className="helper">Loading active sessions…</p>}{!loading && !sessions.length && <Empty text="No session records are currently registered." />}</div><div className="button-row"><button className="secondary" disabled={busy || sessions.filter(item => item.session_status === 'active').length < 2} onClick={() => void revokeOthers()}>Log out all other devices</button><button className="secondary" disabled={loading} onClick={() => void load()}>Refresh sessions</button></div></section>
}

function Settings({ notice, role }: AppProps & { role: string }) {
  const [exporting, setExporting] = useState(false)
  const [backup, setBackup] = useState<BackupPayload | null>(null)
  const [importName, setImportName] = useState('')
  const [integrity, setIntegrity] = useState<FinancialIntegrityCheck[] | null>(null)
  const canExport = role === 'owner' || role === 'administrator'
  const [checking, setChecking] = useState(false)
  const canReconcile = role === 'owner' || role === 'administrator' || role === 'accountant'
  const runIntegrity = async () => {
    setChecking(true)
    try {
      const result = await workspaceRepository.financialIntegrityReport()
      setIntegrity(result)
      notice(`Financial Integrity check completed from the database: ${result.filter(check => check.status !== 'ok').length} check(s) need review.`)
    } catch (error) {
      notice(error instanceof Error ? error.message : 'Financial Integrity check failed; no records were changed.')
    } finally { setChecking(false) }
  }
  const exportBackup = async (format: 'json' | 'xlsx' | 'zip') => {
    setExporting(true)
    try {
      const payload = await collectBackup()
      if (format === 'json') await downloadJsonBackup(payload)
      if (format === 'xlsx') await downloadXlsxBackup(payload)
      if (format === 'zip') await downloadZipBackup(payload)
      const { error } = await rawClient().from('backup_history').insert({ export_type: 'full', file_name: `ISTH_BACKUP_${format}`, schema_version: '20261229162000', application_version: '0.3.0', record_counts: backupCounts(payload), status: 'completed', created_by: (await supabase?.auth.getUser())?.data.user?.id })
      if (error) throw error
      notice(`Complete ${format.toUpperCase()} backup generated, including archived and hidden records.`)
    } catch (error) { notice(error instanceof Error ? error.message : 'Could not generate backup.') }
    finally { setExporting(false) }
  }
  const importFile = async (file: File | undefined) => {
    if (!file) return
    try { const payload = await readBackupFile(file); setBackup(payload); setImportName(file.name); notice('Backup validated for structure. Review the preview before any future restore operation.') }
    catch (error) { notice(error instanceof Error ? error.message : 'Backup validation failed.') }
  }
  return <><Intro title="Settings & administration" text="Owner-controlled configuration, data portability, security posture, and record management." /><div className="settings-grid"><ActiveSessionsPanel notice={notice} /><section className="panel settings-card full-width"><div className="panel-head"><div><p className="eyebrow">SYSTEM HEALTH</p><h3>Financial Integrity</h3><p>Read-only database checks compare source records, ledgers, inventory, invoice costs, journals, and invoice sequences.</p></div><Activity size={18} /></div><p className="muted">Checks never repair or overwrite source data. Each discrepancy includes affected record IDs and a suggested controlled follow-up.</p>{canReconcile ? <button className="primary" disabled={checking} onClick={() => void runIntegrity()}>{checking ? 'Checking database…' : integrity ? 'Run checks again' : 'Run Financial Integrity checks'}</button> : <p className="helper">Available to owners, administrators, and accountants. Your current role is read-only for reconciliation.</p>}{integrity && <div className="integrity-results"><div className="integrity-summary"><b>{integrity.filter(item => item.status === 'ok').length} passed</b><b className={integrity.some(item => item.status !== 'ok') ? 'text-danger' : ''}>{integrity.filter(item => item.status !== 'ok').length} need attention</b><span>{integrity.length} checks · read-only</span></div><div className="integrity-list">{integrity.map((item, index) => <article className={`integrity-item ${item.status === 'ok' ? 'integrity-ok' : 'integrity-alert'}`} key={`${item.check_name}-${index}`}><div className="integrity-title"><b>{item.check_name}</b><span className={`status-badge ${item.status === 'ok' ? 'issued' : 'cancelled'}`}>{item.status === 'ok' ? 'Passed' : 'Review'}</span></div><div className="integrity-values"><span>Expected <b>{item.expected_value}</b></span><span>Actual <b>{item.actual_value}</b></span><span>Difference <b>{item.difference}</b></span></div>{Array.isArray(item.affected_records) && item.affected_records.length > 0 && <details><summary>{item.affected_records.length} affected record(s) · first 50 shown</summary><code>{JSON.stringify(item.affected_records)}</code></details>}<p>{item.recommended_correction}</p></article>)}</div></div>}</section><section className="panel settings-card"><div className="panel-head"><div><h3>General settings</h3><p>Business defaults used by the portable data model.</p></div><Settings2 size={18} /></div><div className="settings-list"><div><span>Business timezone</span><b>Asia/Kolkata</b></div><div><span>Currency</span><b>INR · integer paise</b></div><div><span>Financial year</span><b>1 April → 31 March</b></div><div><span>Current role</span><b>{role.replaceAll('_', ' ')}</b></div></div></section><section className="panel settings-card"><div className="panel-head"><div><h3>Invoice settings</h3><p>Automatic category and financial-year numbering.</p></div><ReceiptText size={18} /></div><div className="category-list">{invoiceCategories.map(item => <div key={item.code}><b>{item.code}</b><span>{item.label}</span><small>{item.description}</small></div>)}</div><p className="helper">Format: ISTH-CATEGORY-FY/SEQUENCE. Allocation is atomic and never runs in frontend JavaScript.</p></section><section className="panel settings-card full-width"><div className="panel-head"><div><h3>Data Management · Export & Backup</h3><p>Complete exports include all supported tables, not only the visible current screen.</p></div><FileArchive size={18} /></div><div className="button-row"><button className="primary" disabled={exporting || !canExport} onClick={() => void exportBackup('zip')}><Download size={15} /> {exporting ? 'Preparing…' : 'Download full ZIP'}</button><button className="secondary" disabled={exporting || !canExport} onClick={() => void exportBackup('json')}><Download size={15} /> JSON</button><button className="secondary" disabled={exporting || !canExport} onClick={() => void exportBackup('xlsx')}><Download size={15} /> XLSX</button></div>{!canExport && <p className="helper">Owner or administrator access is required to export workspace data.</p>}<div className="import-box"><div><b>Import & Restore preview</b><p>Validate metadata, supported tables, and record counts before an owner-authorized merge or full restoration.</p></div><label className="secondary upload-btn"><Upload size={15} /> Choose backup<input type="file" accept=".json,.zip" onChange={e => void importFile(e.target.files?.[0])} /></label></div>{backup && <div className="backup-preview"><b>{importName}</b><span>Schema {String(backup.metadata.schema_version ?? 'unknown')}</span><span>Exported {String(backup.metadata.export_timestamp ?? 'unknown')}</span><pre>{JSON.stringify(backupCounts(backup), null, 2)}</pre><p className="helper">Preview passed. A full restoration must be performed through a separately authorized migration operation; the existing database is not silently overwritten.</p></div>}</section><section className="panel settings-card full-width"><div className="panel-head"><div><h3>Database portability</h3><p>Migration dependencies are explicit rather than hidden inside the UI.</p></div><ShieldCheck size={18} /></div><p className="muted">Export PostgreSQL-compatible records, apply versioned schema migrations to the destination, import in dependency order, restore storage attachments and authentication separately, rebuild indexes, validate financial totals and invoice sequences, test RLS with each role, then switch the database adapter configuration. Supabase-specific RPCs are isolated in <code>src/lib/repositories.ts</code>.</p><div className="portability-steps"><span>1. Export</span><span>2. Schema</span><span>3. Dependencies</span><span>4. Validate</span><span>5. Switch adapter</span></div></section><section className="panel settings-card full-width"><div className="panel-head"><div><h3>Scope and known limitations</h3><p>Do not interpret a passing subset of checks as a zero-error certification.</p></div><ShieldCheck size={18} /></div><p className="muted">The current schema does not yet capture invoice tax components, partial payment/refund reversals, complete double-entry posting for sales and expenses, or PDF/XLSX transaction report exports. The integrity routine flags known invoice/payment/inventory/COGS/journal/sequence mismatches, but it cannot certify uncaptured workflows. Migration application and live role/database tests must be completed in the connected Supabase project before production sign-off.</p></section></div></>
}
