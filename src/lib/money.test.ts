import { describe, expect, it } from 'vitest'
import { allocateOrderDiscount, discountAmount, formatINR, parseRupees } from './money'

describe('INR paise calculations', () => {
  it('parses rupees to integer paise exactly', () => {
    expect(parseRupees('1000')).toBe(100000)
    expect(parseRupees('12.3')).toBe(1230)
    expect(parseRupees('0.05')).toBe(5)
    expect(() => parseRupees('1.001')).toThrow()
    expect(() => parseRupees('-1')).toThrow()
  })
  it('calculates percent and fixed discounts in paise', () => {
    expect(discountAmount(100000, 'percent', 40)).toBe(40000)
    expect(discountAmount(100000, 'fixed', 20000)).toBe(20000)
    expect(() => discountAmount(1000, 'percent', 101)).toThrow()
    expect(() => discountAmount(1000, 'fixed', 1001)).toThrow()
  })
  it('allocates bill discounts proportionally and preserves every paise', () => {
    expect(allocateOrderDiscount([10000, 20000, 30000], 10001)).toEqual([1666, 3333, 5002])
    expect(allocateOrderDiscount([0, 0], 0)).toEqual([0, 0])
    expect(() => allocateOrderDiscount([100], 101)).toThrow()
  })
  it('formats INR', () => expect(formatINR(123456)).toContain('1,234.56'))
})
