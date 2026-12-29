import { describe, expect, it } from 'vitest'
import { catalogueImportSummary, catalogueSku, isthCatalogue, validateCatalogue } from './catalogue'

describe('ISTH catalogue import source', () => {
  it('contains the requested product and variant counts without promotion prices', () => {
    expect(validateCatalogue()).toEqual([])
    expect(catalogueImportSummary).toEqual({
      products: 36,
      variants: 88,
      pricedVariants: 87,
      missingPrices: 1,
      oldCollectionProducts: 10,
      newCollectionProducts: 26,
      newCollectionVariantsBySize: { '50 ml': 26, '6 ml': 26, '10 ml': 26 },
    })
  })

  it('leaves Sweet Seduction unpriced and does not invent a size', () => {
    const product = isthCatalogue.find(item => item.name === 'Sweet Seduction')
    expect(product?.variants).toEqual([{ name: 'Size not specified', sizeMl: null, originalMrpRupees: null, category: 'PERFUME' }])
  })

  it('keeps original MRPs from the source table for representative products and sizes', () => {
    const hawas = isthCatalogue.find(item => item.name === 'Hawas For Him')
    expect(hawas?.variants.map(variant => [variant.name, variant.originalMrpRupees])).toEqual([
      ['50 ml', 1498], ['6 ml', 417], ['10 ml', 583],
    ])
    const kawaii = isthCatalogue.find(item => item.name === 'Kawaii Marshmallow')
    expect(kawaii?.variants[0].originalMrpRupees).toBe(1699)
  })

  it('generates deterministic, distinct SKUs per collection, product and size', () => {
    expect(catalogueSku('NEW 26 COLLECTION', 'Hawas For Him', '6 ml')).toBe('ISTH-NEW26-HAWAS-FOR-HIM-6ML')
    expect(catalogueSku('NEW 26 COLLECTION', 'Hawas For Him', '10 ml')).not.toBe(catalogueSku('NEW 26 COLLECTION', 'Hawas For Him', '6 ml'))
  })
})
