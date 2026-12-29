import { useCallback, useEffect, useMemo, useState } from 'react'
import type { FormEvent, ReactNode } from 'react'
import { Activity, ArrowDownRight, ArrowUpRight, Boxes, CircleDollarSign, Eye, EyeOff, FileText, LayoutDashboard, LogOut, PackagePlus, ReceiptText, RefreshCw, Search, ShoppingBag, Users, WalletCards } from 'lucide-react'
import type { Session } from '@supabase/supabase-js'
import { allocateOrderDiscount, discountAmount, formatINR, parseRupees, type DiscountKind } from './lib/money'
import { summarizeProfit } from './lib/overview'
import { isSupabaseConfigured, supabase } from './lib/supabase'

type Page = 'overview' | 'inventory' | 'billing' | 'sales' | 'expenses' | 'customers'
type Product = { id: string; name: string }
type Variant = { id: string; product_id: string; name: string; sku: string | null; mrp_paise: number | null; b2b_price_paise: number | null; d2c_price_paise: number | null; average_cost_paise: number; quantity_on_hand: number; reorder_level: number; is_active: boolean; products?: Product | null }
type Invoice = { id: string; invoice_number: string | null; customer_name: string; customer_phone: string | null; customer_type: string; grand_total_paise: number; discount_total_paise: number; amount_paid_paise: number; payment_status: string; payment_method: string | null; invoice_date: string; cogs_paise: number; gross_profit_paise: number }
type Expense = { id: string; title: string; category: string; amount_paise: number; expense_date: string; vendor: string | null; payment_method: string }
type CartLine = { variant: Variant; quantity: number; discountKind: DiscountKind; discountValue: string }
const nav: { id: Page; label: string; icon: typeof LayoutDashboard }[] = [
  { id: 'overview', label: 'Overview', icon: LayoutDashboard }, { id: 'inventory', label: 'Inventory', icon: Boxes },
  { id: 'billing', label: 'Billing', icon: ReceiptText }, { id: 'sales', label: 'Sales', icon: ShoppingBag },
  { id: 'expenses', label: 'Expenses', icon: WalletCards }, { id: 'customers', label: 'Customers', icon: Users },
]
const today = () => new Date().toLocaleDateString('en-CA', { timeZone: 'Asia/Kolkata' })
const humanDate = (date: string) => new Intl.DateTimeFormat('en-IN', { dateStyle: 'medium', timeZone: 'Asia/Kolkata' }).format(new Date(`${date}T12:00:00+05:30`))

export default function App() {
  const [session, setSession] = useState<Session | null>(null)
  const [authReady, setAuthReady] = useState(false)
  const [authorized, setAuthorized] = useState(false)
  const [authError, setAuthError] = useState('')
  const [busy, setBusy] = useState(false)
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [showPassword, setShowPassword] = useState(false)
  const [page, setPage] = useState<Page>('overview')
  const [notice, setNotice] = useState('')
  const [search, setSearch] = useState('')
  const [variants, setVariants] = useState<Variant[]>([])
  const [invoices, setInvoices] = useState<Invoice[]>([])
  const [expenses, setExpenses] = useState<Expense[]>([])
  const [customers, setCustomers] = useState<Array<{id:string;name:string;phone:string|null;email:string|null;created_at:string}>>([])
  const [loading, setLoading] = useState(false)

  useEffect(() => {
    if (!supabase) { setAuthReady(true); return }
    supabase.auth.getSession().then(({ data }) => { setSession(data.session); setAuthReady(true) })
    const { data: listener } = supabase.auth.onAuthStateChange((_event, next) => setSession(next))
    return () => listener.subscription.unsubscribe()
  }, [])

  useEffect(() => {
    let live = true
    if (!session || !supabase) { setAuthorized(false); return }
    supabase.rpc('is_workspace_admin').then(({ data, error }) => {
      if (!live) return
      setAuthorized(Boolean(data) && !error)
      if (error) setNotice(error.message)
    })
    return () => { live = false }
  }, [session])

  const refresh = useCallback(async () => {
    if (!supabase || !session || !authorized) return
    setLoading(true); setNotice('')
    try {
      const results = await Promise.all([
        supabase.from('product_variants').select('id,product_id,name,sku,mrp_paise,b2b_price_paise,d2c_price_paise,average_cost_paise,quantity_on_hand,reorder_level,is_active,products(name)').eq('is_active', true).order('name').limit(1000),
        supabase.from('invoices').select('id,invoice_number,customer_name,customer_phone,customer_type,grand_total_paise,discount_total_paise,amount_paid_paise,payment_status,payment_method,invoice_date,cogs_paise,gross_profit_paise').eq('status', 'finalized').order('invoice_date', { ascending: false }).limit(2000),
        supabase.from('expenses').select('id,title,category,amount_paise,expense_date,vendor,payment_method').is('reversed_at', null).order('expense_date', { ascending: false }).limit(2000),
        supabase.from('customers').select('id,name,phone,email,created_at').is('archived_at', null).order('created_at', { ascending: false }).limit(1000),
      ])
      const error = results.find(result => result.error)?.error
      if (error) throw error
      setVariants((results[0].data ?? []) as unknown as Variant[])
      setInvoices((results[1].data ?? []) as unknown as Invoice[])
      setExpenses((results[2].data ?? []) as unknown as Expense[])
      setCustomers((results[3].data ?? []) as unknown as typeof customers)
    } catch (error) { setNotice(error instanceof Error ? error.message : 'Could not load business data.') }
    finally { setLoading(false) }
  }, [session, authorized])

  useEffect(() => { void refresh() }, [refresh])

  const signIn = async (event: FormEvent) => {
    event.preventDefault(); if (!supabase) return
    setBusy(true); setAuthError('')
    const { error } = await supabase.auth.signInWithPassword({ email, password })
    if (error) setAuthError('Sign-in failed. Check the email and password for this Supabase project.')
    setBusy(false)
  }

  if (!isSupabaseConfigured) return <SetupScreen />
  if (!authReady) return <div className="center-screen"><span className="spinner" />Connecting to ISTH workspace…</div>
  if (!session) return <main className="login-page"><div className="login-card"><Brand /><p className="eyebrow">OWNER WORKSPACE</p><h1>Welcome back</h1><p className="muted">Sign in with your ISTH Supabase account to continue.</p><form onSubmit={signIn} className="stack"><label>Email address<input type="email" autoComplete="username" required value={email} onChange={e => setEmail(e.target.value)} /></label><label>Password<span className="password-field"><input type={showPassword ? 'text' : 'password'} autoComplete="current-password" required value={password} onChange={e => setPassword(e.target.value)} /><button type="button" className="password-toggle" aria-label={showPassword ? 'Hide password' : 'Show password'} aria-pressed={showPassword} onClick={() => setShowPassword(value => !value)}>{showPassword ? <EyeOff size={17} /> : <Eye size={17} />}</button></span></label>{authError && <p className="error">{authError}</p>}<button className="primary" disabled={busy}>{busy ? 'Signing in…' : 'Sign in securely'}</button></form><p className="fine-print">Access is restricted by database-level ISTH administrator policies.</p></div></main>
  if (!authorized) return <main className="center-screen"><div className="notice-card"><Brand /><h1>Workspace access not configured</h1><p>Your account is signed in, but it is not mapped to an active row in <code>admin_profiles</code> or <code>owner_access</code>. An existing project administrator must grant access securely.</p><button className="secondary" onClick={() => supabase?.auth.signOut()}>Sign out</button></div></main>

  return <div className="app-shell">
    <aside className="sidebar"><Brand /><div className="workspace-tag"><span className="status-dot" /> ISTH FRAGRANCE <small>BUSINESS WORKSPACE</small></div><nav>{nav.map(item => <button key={item.id} className={page === item.id ? 'nav-item active' : 'nav-item'} onClick={() => { setPage(item.id); setSearch(''); setNotice('') }}><item.icon size={18} strokeWidth={1.8} /><span>{item.label}</span>{item.id === 'inventory' && variants.some(v => v.quantity_on_hand <= v.reorder_level) && <span className="nav-alert" />}</button>)}</nav><div className="sidebar-bottom"><p className="muted tiny">Signed in as<br /><strong>{session.user.email}</strong></p><button className="logout" onClick={() => supabase?.auth.signOut()}><LogOut size={16} /> Sign out</button></div></aside>
    <main className="main-area"><header className="topbar"><div><p className="eyebrow">ISTH FRAGRANCE · OPERATIONS</p><h1>{nav.find(item => item.id === page)?.label}</h1></div><div className="top-actions"><span className="date-pill">{humanDate(today())}</span><button className="icon-btn" onClick={() => void refresh()} aria-label="Refresh data"><RefreshCw size={17} className={loading ? 'spin' : ''} /></button></div></header>
      {notice && <div className="notice" role="status">{notice}<button onClick={() => setNotice('')} aria-label="Dismiss">×</button></div>}
      {page === 'overview' && <Overview invoices={invoices} expenses={expenses} variants={variants} />}
      {page === 'inventory' && <Inventory variants={variants} refresh={refresh} notice={setNotice} search={search} setSearch={setSearch} />}
      {page === 'billing' && <Billing variants={variants} refresh={refresh} notice={setNotice} />}
      {page === 'sales' && <Sales invoices={invoices} search={search} setSearch={setSearch} />}
      {page === 'expenses' && <Expenses expenses={expenses} refresh={refresh} notice={setNotice} />}
      {page === 'customers' && <Customers customers={customers} invoices={invoices} search={search} setSearch={setSearch} />}
      <footer className="app-footer"><span>ISTH · BUSINESS MANAGEMENT</span></footer>
    </main>
  </div>
}

function Brand() { return <div className="brand-lockup"><img src={`${import.meta.env.BASE_URL}brand/isth-logo.svg`} alt="ISTH" /><span>BUSINESS<br />MANAGEMENT</span></div> }
function SetupScreen() { return <main className="center-screen"><div className="notice-card"><Brand /><h1>Connect Supabase</h1><p>Add <code>VITE_SUPABASE_URL</code> and <code>VITE_SUPABASE_ANON_KEY</code> to <code>.env.local</code>, then restart the dev server. Never use a service-role key in the browser.</p></div></main> }
function Metric({ label, value, detail, icon: Icon, tone = '' }: {label:string;value:string;detail:string;icon:typeof Activity;tone?:string}) { return <div className="metric-card"><div className={`metric-icon ${tone}`}><Icon size={18} /></div><p>{label}</p><strong>{value}</strong><small>{detail}</small></div> }

function Overview({ invoices, expenses, variants }: { invoices:Invoice[]; expenses:Expense[]; variants:Variant[] }) {
  const netSales = invoices.reduce((s, x) => s + x.grand_total_paise, 0)
  const profitSummary = summarizeProfit(invoices)
  const opEx = expenses.reduce((s, x) => s + x.amount_paise, 0)
  const net = profitSummary.grossProfitPaise - opEx
  const inventoryValue = variants.reduce((s, v) => s + v.quantity_on_hand * v.average_cost_paise, 0)
  const receivables = invoices.reduce((s, x) => s + Math.max(0, x.grand_total_paise - x.amount_paid_paise), 0)
  const lowStock = variants.filter(v => v.quantity_on_hand <= v.reorder_level).length
  const bars = useMemo(() => [...invoices].slice(0, 7).reverse(), [invoices])
  const max = Math.max(1, ...bars.map(i => i.grand_total_paise))
  return <><div className="welcome-row"><div><h2>Business at a glance</h2><p className="muted">Totals include invoices already saved in this workspace. Invoice list is limited to the latest 2,000 records.</p></div><span className="live-pill"><span className="status-dot" /> LIVE DATA</span></div>
    {profitSummary.incompleteInvoiceCount > 0 && <div className="notice profit-warning" role="status"><span>{profitSummary.incompleteInvoiceCount} existing invoice{profitSummary.incompleteInvoiceCount === 1 ? '' : 's'} have no recorded inventory cost. Sales include these saved records, but profit is unavailable until their cost basis is verified.</span></div>}
    <section className="metrics-grid"><Metric label="Net sales" value={formatINR(netSales)} detail={`${invoices.length} saved finalized invoices`} icon={CircleDollarSign} tone="amber" /><Metric label="Gross profit" value={profitSummary.isComplete ? formatINR(profitSummary.grossProfitPaise) : 'Unavailable'} detail={profitSummary.isComplete ? `COGS ${formatINR(profitSummary.cogsPaise)}` : `Cost missing for ${profitSummary.incompleteInvoiceCount} invoice${profitSummary.incompleteInvoiceCount === 1 ? '' : 's'}`} icon={ArrowUpRight} tone={profitSummary.isComplete ? 'green' : ''} /><Metric label="Net operating result" value={profitSummary.isComplete ? formatINR(net) : 'Unavailable'} detail={profitSummary.isComplete ? `Expenses ${formatINR(opEx)}` : 'Profit cannot be confirmed'} icon={ArrowDownRight} tone={!profitSummary.isComplete ? '' : net < 0 ? 'red' : 'green'} /><Metric label="Inventory at cost" value={formatINR(inventoryValue)} detail={`${variants.reduce((s,v)=>s+v.quantity_on_hand,0)} units on hand`} icon={Boxes} tone="blue" /><Metric label="Receivables" value={formatINR(receivables)} detail="Finalized bills less recorded payments" icon={WalletCards} tone="amber" /><Metric label="Reorder attention" value={String(lowStock)} detail="At or below configured threshold" icon={PackagePlus} tone={lowStock ? 'red' : 'green'} /></section>
    <section className="dashboard-grid"><div className="panel"><div className="panel-head"><div><h3>Recent sales</h3><p>Latest finalized invoices</p></div><FileText size={18} /></div>{bars.length ? <div className="sales-bars">{bars.map(i => <div className="sale-bar-row" key={i.id}><span>{humanDate(i.invoice_date)}</span><div className="bar-track"><i style={{ width: `${Math.max(3, i.grand_total_paise / max * 100)}%` }} /></div><b>{formatINR(i.grand_total_paise)}</b></div>)}</div> : <Empty text="No finalized invoices yet. Complete a bill to see sales here." />}</div>
      <div className="panel"><div className="panel-head"><div><h3>Stock watch</h3><p>Variants at or below reorder level</p></div><Boxes size={18} /></div>{variants.filter(v => v.quantity_on_hand <= v.reorder_level).slice(0, 6).map(v => <div className="watch-row" key={v.id}><div><b>{v.products?.name ?? 'Product'} · {v.name}</b><small>{v.sku || 'No SKU'}</small></div><span className="stock-low">{v.quantity_on_hand} left</span></div>)}{!lowStock && <Empty text="No low-stock variants." />}</div></section>
  </>
}
function Empty({ text }: {text:string}) { return <div className="empty-state"><span className="empty-mark">—</span><p>{text}</p></div> }

function Inventory({ variants, refresh, notice, search, setSearch }: {variants:Variant[];refresh:()=>Promise<void>;notice:(s:string)=>void;search:string;setSearch:(s:string)=>void}) {
  const [form, setForm] = useState({ name:'', variant:'', sku:'', mrp:'', b2b:'', d2c:'', reorder:'0' })
  const [saving, setSaving] = useState(false)
  const filtered = variants.filter(v => `${v.products?.name ?? ''} ${v.name} ${v.sku ?? ''}`.toLowerCase().includes(search.toLowerCase()))
  const add = async (event:FormEvent) => {
    event.preventDefault(); if (!supabase) return
    setSaving(true); notice('')
    try {
      const mrp = form.mrp ? parseRupees(form.mrp) : null, b2b = form.b2b ? parseRupees(form.b2b) : null, d2c = form.d2c ? parseRupees(form.d2c) : null
      if (b2b === null && d2c === null) throw new Error('Enter at least one selling price.')
      const { data: product, error: productError } = await supabase.from('products').insert({ name:form.name.trim(), mrp_paise:mrp, b2b_price_paise:b2b, d2c_price_paise:d2c }).select('id').single()
      if (productError) throw productError
      const { error: variantError } = await supabase.from('product_variants').insert({ product_id:product.id, name:form.variant.trim(), sku:form.sku.trim() || null, mrp_paise:mrp, b2b_price_paise:b2b, d2c_price_paise:d2c, reorder_level:Number(form.reorder) || 0 })
      if (variantError) throw new Error(`Product was saved, but its variant could not be saved: ${variantError.message}`)
      setForm({ name:'', variant:'', sku:'', mrp:'', b2b:'', d2c:'', reorder:'0' }); notice('Product variant saved. Use Add stock to record an opening balance with its unit cost.'); await refresh()
    } catch (error) { notice(error instanceof Error ? error.message : 'Could not save the product.') }
    finally { setSaving(false) }
  }
  const stock = async (v:Variant) => {
    const q = window.prompt(`Opening stock / adjustment quantity for ${v.products?.name ?? ''} ${v.name} (use a negative number to reduce):`)
    if (!q) return
    const delta = Number(q)
    if (!Number.isSafeInteger(delta) || delta === 0) { notice('Enter a non-zero whole number.'); return }
    const reason = window.prompt('Reason for this stock movement:')
    if (!reason?.trim()) { notice('A reason is required.'); return }
    let cost = 0
    if (delta > 0) { const entered = window.prompt('Unit cost in INR (leave blank to keep current average cost):') ?? ''; try { cost = entered ? parseRupees(entered) : 0 } catch (error) { notice(error instanceof Error ? error.message : 'Invalid unit cost.'); return } }
    const { error } = await supabase!.rpc('adjust_inventory', { p_variant_id:v.id, p_delta:delta, p_reason:reason, p_movement_type:delta > 0 ? 'opening_stock' : 'adjustment', p_unit_cost_paise:cost })
    if (error) notice(error.message); else { notice('Audited stock movement recorded.'); await refresh() }
  }
  return <><div className="section-intro"><div><h2>Variant inventory</h2><p>Stock quantities change only through audited inventory functions.</p></div><div className="search-box"><Search size={16}/><input placeholder="Search product, variant or SKU" value={search} onChange={e=>setSearch(e.target.value)} /></div></div>
    <div className="panel table-panel"><Table><thead><tr><th>Product / variant</th><th>SKU</th><th>Sell price</th><th>Average cost</th><th>On hand</th><th>Reorder at</th><th></th></tr></thead><tbody>{filtered.map(v=><tr key={v.id}><td><b>{v.products?.name ?? '—'}</b><small className="cell-sub">{v.name}</small></td><td>{v.sku || '—'}</td><td>{formatINR(v.d2c_price_paise ?? v.b2b_price_paise ?? 0)}</td><td>{formatINR(v.average_cost_paise)}</td><td><span className={v.quantity_on_hand <= v.reorder_level ? 'stock-low' : 'stock-ok'}>{v.quantity_on_hand}</span></td><td>{v.reorder_level}</td><td><button className="small-btn" onClick={()=>void stock(v)}>Adjust stock</button></td></tr>)}</tbody></Table>{!filtered.length && <Empty text="No matching variants yet."/>}</div>
    <div className="panel form-panel"><div className="panel-head"><div><h3>Add a product variant</h3><p>Prices and inventory are maintained per size/variant.</p></div><PackagePlus size={18}/></div><form className="form-grid" onSubmit={add}><label>Product name<input required value={form.name} onChange={e=>setForm({...form,name:e.target.value})}/></label><label>Variant / size<input required placeholder="e.g. 10 ml" value={form.variant} onChange={e=>setForm({...form,variant:e.target.value})}/></label><label>SKU<input value={form.sku} onChange={e=>setForm({...form,sku:e.target.value})}/></label><label>MRP (₹)<input inputMode="decimal" value={form.mrp} onChange={e=>setForm({...form,mrp:e.target.value})}/></label><label>B2B price (₹)<input inputMode="decimal" value={form.b2b} onChange={e=>setForm({...form,b2b:e.target.value})}/></label><label>D2C price (₹)<input inputMode="decimal" value={form.d2c} onChange={e=>setForm({...form,d2c:e.target.value})}/></label><label>Reorder threshold<input type="number" min="0" step="1" value={form.reorder} onChange={e=>setForm({...form,reorder:e.target.value})}/></label><button className="primary form-submit" disabled={saving}>{saving?'Saving…':'Save product variant'}</button></form><p className="helper">Create at zero stock. Then use “Adjust stock” with a reason and unit cost to record opening inventory.</p></div>
  </>
}
function Table({children}:{children:ReactNode}) { return <div className="table-wrap"><table>{children}</table></div> }

function Billing({ variants, refresh, notice }: {variants:Variant[];refresh:()=>Promise<void>;notice:(s:string)=>void}) {
  const [kind, setKind] = useState<'D2C'|'B2B'>('D2C')
  const [cart, setCart] = useState<CartLine[]>([])
  const [customer, setCustomer] = useState({name:'',phone:'',email:''})
  const [discountKind, setDiscountKind] = useState<DiscountKind>('none')
  const [discountValue, setDiscountValue] = useState('')
  const [paymentMethod, setPaymentMethod] = useState('UPI')
  const [paid, setPaid] = useState('')
  const [saving, setSaving] = useState(false)
  const [lastInvoice, setLastInvoice] = useState('')
  const totals = useMemo(() => {
    try {
      const gross = cart.reduce((s,line)=>s + ((kind === 'B2B' ? line.variant.b2b_price_paise : line.variant.d2c_price_paise) ?? 0) * line.quantity,0)
      const lineDiscounts = cart.map(line => {
        const price = (kind === 'B2B' ? line.variant.b2b_price_paise : line.variant.d2c_price_paise) ?? 0
        return discountAmount(price * line.quantity,line.discountKind,line.discountKind==='fixed'?parseRupees(line.discountValue || '0'):Number(line.discountValue || 0))
      })
      const afterLines = cart.map((line,index)=>((kind==='B2B'?line.variant.b2b_price_paise:line.variant.d2c_price_paise) ?? 0)*line.quantity-lineDiscounts[index])
      const eligible = afterLines.reduce((s,n)=>s+n,0)
      const orderDiscount = discountAmount(eligible,discountKind,discountKind==='fixed'?parseRupees(discountValue || '0'):Number(discountValue || 0))
      const allocations = allocateOrderDiscount(afterLines,orderDiscount)
      return {gross,lineDiscounts,afterLines,eligible,orderDiscount,allocations,total:eligible-orderDiscount,discountTotal:lineDiscounts.reduce((s,n)=>s+n,0)+orderDiscount,error:''}
    } catch (error) {
      return {gross:0,lineDiscounts:cart.map(()=>0),afterLines:[],eligible:0,orderDiscount:0,allocations:[],total:0,discountTotal:0,error:error instanceof Error?error.message:'Check discount values.'}
    }
  },[cart,kind,discountKind,discountValue])
  const add = (v:Variant) => {
    const price = kind==='B2B' ? v.b2b_price_paise : v.d2c_price_paise
    if (price == null) { notice(`Set a ${kind} price for ${v.products?.name ?? v.name} first.`); return }
    setCart(prev=>{const existing=prev.find(x=>x.variant.id===v.id);return existing?prev.map(x=>x.variant.id===v.id?{...x,quantity:x.quantity+1}:x):[...prev,{variant:v,quantity:1,discountKind:'none',discountValue:''}]})
  }
  const lineUpdate = (id:string, patch:Partial<CartLine>) => setCart(prev=>prev.map(x=>x.variant.id===id?{...x,...patch}:x))
  const finalize = async (event:FormEvent) => {
    event.preventDefault(); if (!supabase) return
    setSaving(true); notice(''); setLastInvoice('')
    try {
      if (!cart.length) throw new Error('Add at least one product.')
      if (totals.error) throw new Error(totals.error)
      const amountPaid = paid.trim() ? parseRupees(paid) : 0
      const { data, error } = await supabase.rpc('finalize_sale', { p_idempotency_key:crypto.randomUUID(), p_payload:{customer_type:kind,customer_name:customer.name,customer_phone:customer.phone,customer_email:customer.email,payment_method:paymentMethod,amount_paid_paise:amountPaid,order_discount_paise:totals.orderDiscount,lines:cart.map(line=>({variant_id:line.variant.id,quantity:line.quantity,discount_type:line.discountKind,discount_value:line.discountKind==='fixed'?parseRupees(line.discountValue || '0'):Number(line.discountValue || 0)}))} })
      if (error) throw error
      const invoiceId = data as string
      setLastInvoice(invoiceId); setCart([]); setCustomer({name:'',phone:'',email:''}); setDiscountKind('none'); setDiscountValue(''); setPaid(''); notice(`Invoice finalized. Reference: ${invoiceId.slice(0,8).toUpperCase()}`); await refresh()
    } catch (error) { notice(error instanceof Error ? error.message : 'Could not finalize this invoice.') }
    finally { setSaving(false) }
  }
  return <><div className="section-intro"><div><h2>Create invoice</h2><p>Server validates current pricing, stock, discounts, payment and inventory in one transaction.</p></div><div className="channel-switch"><button type="button" className={kind==='D2C'?'selected':''} onClick={()=>setKind('D2C')}>Individual</button><button type="button" className={kind==='B2B'?'selected':''} onClick={()=>setKind('B2B')}>Business</button></div></div>
    {lastInvoice && <div className="success-banner"><b>Sale saved successfully.</b> Invoice ID {lastInvoice}<span>PDF/print rendering from the legacy template is not yet connected.</span></div>}
    <div className="billing-grid"><section className="panel"><div className="panel-head"><div><h3>Catalogue</h3><p>{variants.length} active variants</p></div><Search size={18}/></div><div className="catalogue-list">{variants.filter(v=>(kind==='B2B'?v.b2b_price_paise:v.d2c_price_paise)!=null).map(v=><button className="catalogue-item" key={v.id} disabled={v.quantity_on_hand<=0} onClick={()=>add(v)}><span><b>{v.products?.name ?? 'Product'}</b><small>{v.name} · {v.sku ?? 'No SKU'} · {v.quantity_on_hand} in stock</small></span><strong>{formatINR((kind==='B2B'?v.b2b_price_paise:v.d2c_price_paise) ?? 0)}</strong><span className="add-mark">+</span></button>)}</div></section>
      <form className="panel invoice-panel" onSubmit={finalize}><div className="panel-head"><div><h3>Invoice details</h3><p>ISTH · {kind} pricing</p></div><ReceiptText size={18}/></div><div className="form-grid two"><label>Customer name<input required value={customer.name} onChange={e=>setCustomer({...customer,name:e.target.value})}/></label><label>Phone<input value={customer.phone} onChange={e=>setCustomer({...customer,phone:e.target.value})}/></label><label>Email<input type="email" value={customer.email} onChange={e=>setCustomer({...customer,email:e.target.value})}/></label><label>Payment method<select value={paymentMethod} onChange={e=>setPaymentMethod(e.target.value)}>{['UPI','Cash','Bank transfer','Card','Other'].map(x=><option key={x}>{x}</option>)}</select></label></div>
        <div className="cart-lines">{cart.map((line,index)=>{const price=(kind==='B2B'?line.variant.b2b_price_paise:line.variant.d2c_price_paise)??0;return <div className="cart-line" key={line.variant.id}><div className="cart-title"><b>{line.variant.products?.name ?? 'Product'} · {line.variant.name}</b><button type="button" className="remove-link" onClick={()=>setCart(cart.filter(x=>x.variant.id!==line.variant.id))}>Remove</button></div><div className="cart-controls"><label>Qty<input type="number" min="1" max={line.variant.quantity_on_hand} value={line.quantity} onChange={e=>lineUpdate(line.variant.id,{quantity:Math.max(1,Number(e.target.value))})}/></label><label>Discount<select value={line.discountKind} onChange={e=>lineUpdate(line.variant.id,{discountKind:e.target.value as DiscountKind,discountValue:''})}><option value="none">None</option><option value="percent">Percent</option><option value="fixed">Fixed ₹</option></select></label>{line.discountKind!=='none'&&<label>{line.discountKind==='percent'?'Discount %':'Discount ₹'}<input inputMode="decimal" value={line.discountValue} onChange={e=>lineUpdate(line.variant.id,{discountValue:e.target.value})}/></label>}<strong>{formatINR(price*line.quantity-(totals.lineDiscounts[index]||0))}</strong></div></div>})}{!cart.length&&<Empty text="Choose products from the catalogue to begin."/>}</div>
        <div className="totals-box"><div><span>Gross subtotal</span><b>{formatINR(totals.gross)}</b></div><div><span>Product discounts</span><b>− {formatINR(totals.lineDiscounts.reduce((s,n)=>s+n,0))}</b></div><div className="discount-control"><span>Bill discount</span><div><select value={discountKind} onChange={e=>setDiscountKind(e.target.value as DiscountKind)}><option value="none">None</option><option value="percent">Percent</option><option value="fixed">Fixed ₹</option></select>{discountKind!=='none'&&<input placeholder={discountKind==='percent'?'%':'₹'} inputMode="decimal" value={discountValue} onChange={e=>setDiscountValue(e.target.value)}/>}</div><b>− {formatINR(totals.orderDiscount)}</b></div>{totals.error&&<small className="error">{totals.error}</small>}<div className="grand-total"><span>Amount due</span><b>{formatINR(totals.total)}</b></div><label className="paid-field">Amount collected now (₹)<input inputMode="decimal" placeholder="0.00 if unpaid" value={paid} onChange={e=>setPaid(e.target.value)}/></label><small className="muted">Order discount allocation per item is saved with the invoice for margin analysis.</small></div>
        <button className="primary full" disabled={saving||!cart.length||Boolean(totals.error)}>{saving?'Finalizing securely…':'Finalize invoice & update stock'}</button></form></div>
  </>
}
function Sales({invoices,search,setSearch}:{invoices:Invoice[];search:string;setSearch:(s:string)=>void}) {
  const filtered=invoices.filter(i=>`${i.invoice_number??''} ${i.customer_name} ${i.customer_phone??''}`.toLowerCase().includes(search.toLowerCase()))
  return <><div className="section-intro"><div><h2>Sales ledger</h2><p>Finalized sales only. Payments are not counted again as revenue.</p></div><div className="search-box"><Search size={16}/><input placeholder="Search invoice or customer" value={search} onChange={e=>setSearch(e.target.value)}/></div></div><div className="panel table-panel"><Table><thead><tr><th>Invoice</th><th>Date</th><th>Customer</th><th>Channel</th><th>Discount</th><th>Paid / status</th><th>Total</th></tr></thead><tbody>{filtered.map(i=><tr key={i.id}><td><b>{i.invoice_number??i.id.slice(0,8)}</b></td><td>{humanDate(i.invoice_date)}</td><td>{i.customer_name}<small className="cell-sub">{i.customer_phone??''}</small></td><td>{i.customer_type}</td><td>{formatINR(i.discount_total_paise)}</td><td>{formatINR(i.amount_paid_paise)}<small className="cell-sub">{i.payment_status}</small></td><td><b>{formatINR(i.grand_total_paise)}</b></td></tr>)}</tbody></Table>{!filtered.length&&<Empty text="No matching finalized sales."/>}</div></>
}
function Expenses({expenses,refresh,notice}:{expenses:Expense[];refresh:()=>Promise<void>;notice:(s:string)=>void}) {
  const [form,setForm]=useState({title:'',category:'Marketing',amount:'',date:today(),vendor:'',method:'UPI'})
  const add=async(e:FormEvent)=>{e.preventDefault();if(!supabase)return;try{const {error}=await supabase.from('expenses').insert({title:form.title,category:form.category,amount_paise:parseRupees(form.amount),expense_date:form.date,vendor:form.vendor||null,payment_method:form.method});if(error)throw error;setForm({...form,title:'',amount:'',vendor:''});notice('Expense saved.');await refresh()}catch(error){notice(error instanceof Error?error.message:'Could not save expense.')}}
  return <><div className="section-intro"><div><h2>Business expenses</h2><p>Operating expenses are distinct from inventory purchases and owner transactions.</p></div></div><div className="panel form-panel"><div className="panel-head"><div><h3>Record expense</h3><p>Enter the transaction once; totals are derived from saved entries.</p></div><WalletCards size={18}/></div><form className="form-grid" onSubmit={add}><label>Expense title<input required value={form.title} onChange={e=>setForm({...form,title:e.target.value})}/></label><label>Category<select value={form.category} onChange={e=>setForm({...form,category:e.target.value})}>{['Raw materials','Packaging','Shipping','Courier','Marketing','Advertising','Rent','Utilities','Software','Salaries','Travel','Office supplies','Miscellaneous'].map(x=><option key={x}>{x}</option>)}</select></label><label>Amount (₹)<input required inputMode="decimal" value={form.amount} onChange={e=>setForm({...form,amount:e.target.value})}/></label><label>Date<input type="date" required value={form.date} onChange={e=>setForm({...form,date:e.target.value})}/></label><label>Vendor / recipient<input value={form.vendor} onChange={e=>setForm({...form,vendor:e.target.value})}/></label><label>Payment method<select value={form.method} onChange={e=>setForm({...form,method:e.target.value})}>{['UPI','Cash','Bank transfer','Card','Other'].map(x=><option key={x}>{x}</option>)}</select></label><button className="primary form-submit">Save expense</button></form></div><div className="panel table-panel"><div className="panel-head"><div><h3>Recent expenses</h3><p>{expenses.length} records loaded</p></div></div><Table><thead><tr><th>Date</th><th>Expense</th><th>Category</th><th>Vendor</th><th>Method</th><th>Amount</th></tr></thead><tbody>{expenses.slice(0,100).map(x=><tr key={x.id}><td>{humanDate(x.expense_date)}</td><td>{x.title}</td><td>{x.category}</td><td>{x.vendor||'—'}</td><td>{x.payment_method}</td><td><b>{formatINR(x.amount_paise)}</b></td></tr>)}</tbody></Table>{!expenses.length&&<Empty text="No expenses recorded."/>}</div></>
}
function Customers({customers,invoices,search,setSearch}:{customers:Array<{id:string;name:string;phone:string|null;email:string|null;created_at:string}>;invoices:Invoice[];search:string;setSearch:(s:string)=>void}) {
  const filtered=customers.filter(c=>`${c.name} ${c.phone??''} ${c.email??''}`.toLowerCase().includes(search.toLowerCase()))
  return <><div className="section-intro"><div><h2>Customer records</h2><p>Profiles are matched by normalized phone number when billing.</p></div><div className="search-box"><Search size={16}/><input placeholder="Search customers" value={search} onChange={e=>setSearch(e.target.value)}/></div></div><div className="panel table-panel"><Table><thead><tr><th>Customer</th><th>Phone</th><th>Email</th><th>Purchases</th><th>Lifetime spend</th><th>Last sale</th></tr></thead><tbody>{filtered.map(c=>{const sales=invoices.filter(i=>i.customer_phone===c.phone);return <tr key={c.id}><td><b>{c.name}</b></td><td>{c.phone||'—'}</td><td>{c.email||'—'}</td><td>{sales.length}</td><td>{formatINR(sales.reduce((s,i)=>s+i.grand_total_paise,0))}</td><td>{sales[0]?humanDate(sales[0].invoice_date):'—'}</td></tr>})}</tbody></Table>{!filtered.length&&<Empty text="No matching customers."/>}</div></>
}
