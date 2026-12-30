export type InventoryCategory = 'PERFUME' | 'OIL'

export type CatalogueProduct = {
  name: string
  collection: 'OLD 10 COLLECTION' | 'NEW 26 COLLECTION'
  category: InventoryCategory
  variants: Array<{ name: string; sizeMl: number | null; originalMrpRupees: number | null; category: InventoryCategory }>
}

const oldPrices: Array<[string, number | null]> = [
  ['Kawaii Marshmallow', 1699],
  ['First Love', 1299],
  ['Cashmere Oud', 1699],
  ['Orion', 1299],
  ["The Ocean's", 1499],
  ['Velvet Night', 1399],
  ['Imperial', 1299],
  ['Northern Star', 1299],
  ['Fiery Soul', 1799],
  ['Sweet Seduction', null],
]

const newProducts: Array<[string, number, number, number]> = [
  ['Vampire Blood', 1332, 750, 1250],
  ['Hawas For Him', 1498, 417, 583],
  ['Hawas Ice', 1498, 417, 583],
  ['Ultra Male', 1332, 417, 583],
  ['Musk Berry', 1332, 417, 583],
  ['Le Male Elixir', 1498, 750, 1250],
  ['Opium Green', 1332, 417, 583],
  ['Club Intense', 1498, 750, 1250],
  ['Yara Lattafa', 1332, 417, 583],
  ['Rose Oud', 1332, 417, 583],
  ['Narciso For Her', 1332, 417, 583],
  ['Gucci Flora', 1332, 417, 583],
  ['PDM Delina', 1332, 417, 583],
  ['Burberry Weekend', 1332, 417, 583],
  ['Armani Code', 1332, 417, 583],
  ['Stronger Amber', 1332, 417, 583],
  ['Kenzo Flower', 1332, 417, 583],
  ['Red Tobacco', 1332, 417, 583],
  ['Gold Intense Oud', 1332, 417, 583],
  ['Wicked Secret', 1332, 417, 583],
  ['CK One', 1332, 417, 583],
  ['Fahrenheit', 1332, 417, 583],
  ['Reef Crystal', 1332, 750, 1250],
  ['Ruh Khus', 1332, 750, 1250],
  ['Bakhoor', 1332, 750, 1250],
  ['Hawaii Musk', 1332, 750, 1250],
]

export const isthCatalogue: CatalogueProduct[] = [
  ...oldPrices.map(([name, originalMrpRupees]) => ({
    name,
    collection: 'OLD 10 COLLECTION' as const,
    category: 'PERFUME' as const,
    variants: [{ name: '30 ml', sizeMl: 30, originalMrpRupees, category: 'PERFUME' as const }],
  })),
  ...newProducts.map(([name, mrp50, mrp6, mrp10]) => ({
    name,
    collection: 'NEW 26 COLLECTION' as const,
    category: 'PERFUME' as const,
    variants: [
      { name: '50 ml', sizeMl: 50, originalMrpRupees: mrp50, category: 'PERFUME' as const },
      { name: '6 ml', sizeMl: 6, originalMrpRupees: mrp6, category: 'PERFUME' as const },
      { name: '10 ml', sizeMl: 10, originalMrpRupees: mrp10, category: 'PERFUME' as const },
    ],
  })),
]

export const inventoryCategories: InventoryCategory[] = ['PERFUME', 'OIL']

export const catalogueImportSummary = {
  products: isthCatalogue.length,
  variants: isthCatalogue.reduce((sum, product) => sum + product.variants.length, 0),
  pricedVariants: isthCatalogue.reduce((sum, product) => sum + product.variants.filter(variant => variant.originalMrpRupees !== null).length, 0),
  missingPrices: isthCatalogue.reduce((sum, product) => sum + product.variants.filter(variant => variant.originalMrpRupees === null).length, 0),
  oldCollectionProducts: isthCatalogue.filter(product => product.collection === 'OLD 10 COLLECTION').length,
  newCollectionProducts: isthCatalogue.filter(product => product.collection === 'NEW 26 COLLECTION').length,
  newCollectionVariantsBySize: {
    '50 ml': isthCatalogue.flatMap(product => product.variants).filter(variant => variant.name === '50 ml').length,
    '6 ml': isthCatalogue.flatMap(product => product.variants).filter(variant => variant.name === '6 ml').length,
    '10 ml': isthCatalogue.flatMap(product => product.variants).filter(variant => variant.name === '10 ml').length,
  },
}

export function catalogueSku(_collection: string, productName: string, variantName: string): string {
  const codes: Record<string, [string, number]> = { 'Kawaii Marshmallow': ['KM',111], 'First Love': ['FL',112], 'Cashmere Oud': ['CO',113], Orion: ['OR',114], "The Ocean's": ['TO',115], 'Velvet Night': ['VN',116], Imperial: ['IM',117], 'Northern Star': ['NS',118], 'Fiery Soul': ['FS',119], 'Sweet Seduction': ['SS',120], 'Vampire Blood': ['VB',121], 'Hawas For Him': ['HH',122], 'Hawas Ice': ['HI',123], 'Ultra Male': ['UM',124], 'Musk Berry': ['MB',125], 'Le Male Elixir': ['LE',126], 'Opium Green': ['OG',127], 'Club Intense': ['CI',128], 'Yara Lattafa': ['YL',129], 'Rose Oud': ['RO',130], 'Narciso For Her': ['NF',131], 'Gucci Flora': ['GF',132], 'PDM Delina': ['PD',133], 'Burberry Weekend': ['BW',134], 'Armani Code': ['AC',135], 'Stronger Amber': ['SA',136], 'Kenzo Flower': ['KF',137], 'Red Tobacco': ['RT',138], 'Gold Intense Oud': ['GI',139], 'Wicked Secret': ['WS',140], 'CK One': ['CK',141], Fahrenheit: ['FH',142], 'Reef Crystal': ['RC',143], 'Ruh Khus': ['RK',144], Bakhoor: ['BK',145], 'Hawaii Musk': ['HM',146] }
  const [code, productId] = codes[productName] ?? ['XX', 999]
  const size = variantName === 'Size not specified' ? 30 : Number(variantName.replace(/[^0-9.]/g, ''))
  return `ISTH-${code}-${String(productId).padStart(3, '0')}-P${size}`
}

export function validateCatalogue(): string[] {
  const errors: string[] = []
  if (catalogueImportSummary.products !== 36) errors.push(`Expected 36 products; got ${catalogueImportSummary.products}.`)
  if (catalogueImportSummary.variants !== 88) errors.push(`Expected 88 variants; got ${catalogueImportSummary.variants}.`)
  if (catalogueImportSummary.pricedVariants !== 87) errors.push(`Expected 87 priced variants; got ${catalogueImportSummary.pricedVariants}.`)
  if (catalogueImportSummary.missingPrices !== 1) errors.push(`Expected 1 unconfigured price; got ${catalogueImportSummary.missingPrices}.`)
  if (Object.values(catalogueImportSummary.newCollectionVariantsBySize).some(count => count !== 26)) errors.push('Each NEW 26 size must have 26 variants.')
  const products = new Set<string>()
  const skus = new Set<string>()
  for (const product of isthCatalogue) {
    const normalizedName = product.name.trim().toLocaleLowerCase('en-IN')
    if (products.has(normalizedName)) errors.push(`Duplicate product name: ${product.name}.`)
    products.add(normalizedName)
    for (const variant of product.variants) {
      if (variant.originalMrpRupees !== null && (!Number.isFinite(variant.originalMrpRupees) || variant.originalMrpRupees <= 0)) errors.push(`Invalid original MRP for ${product.name} ${variant.name}.`)
      const sku = catalogueSku(product.collection, product.name, variant.name)
      if (skus.has(sku)) errors.push(`Duplicate SKU: ${sku}.`)
      skus.add(sku)
    }
  }
  return errors
}
