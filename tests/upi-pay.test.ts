import { describe, expect, it } from 'vitest';
import {
  buildUpiPayUri,
  formatUpiAmount,
  isValidUpiId,
} from '@/lib/payments/upi';

describe('isValidUpiId', () => {
  it('accepts ordinary retailer-facing VPAs', () => {
    for (const vpa of [
      'maharanitraders@paytm',
      'shop.name@okhdfcbank',
      '9876543210@paytm',
      'a1@axl',
      'my-shop_1@ybl',
      '  padded@icici  ',
    ]) {
      expect(isValidUpiId(vpa), vpa).toBe(true);
    }
  });

  it('rejects malformed values and non-strings', () => {
    for (const vpa of [
      '',
      '   ',
      'shop',
      '@paytm',
      'shop@',
      'a@b',
      'shop@pay tm',
      'shop@@paytm',
      'shop@paytm.extra',
      'shop space@paytm',
      null,
      undefined,
      42,
      {},
    ]) {
      expect(isValidUpiId(vpa), String(vpa)).toBe(false);
    }
  });
});

describe('formatUpiAmount', () => {
  it('formats paise as rupees with two decimals', () => {
    expect(formatUpiAmount(0)).toBe('0.00');
    expect(formatUpiAmount(5)).toBe('0.05');
    expect(formatUpiAmount(50)).toBe('0.50');
    expect(formatUpiAmount(100)).toBe('1.00');
    expect(formatUpiAmount(150050)).toBe('1500.50');
    expect(formatUpiAmount(123456789)).toBe('1234567.89');
  });
});

describe('buildUpiPayUri', () => {
  it('builds a complete pay link with encoded fields', () => {
    const uri = buildUpiPayUri({
      vpa: 'maharanitraders@paytm',
      payeeName: 'Maharani Traders',
      amountPaise: 245050,
      note: 'Order MM-1042',
    });
    expect(uri).toBe(
      'upi://pay?pa=maharanitraders%40paytm&pn=Maharani%20Traders&am=2450.50&cu=INR&tn=Order%20MM-1042',
    );
  });

  it('omits amount and note when not provided', () => {
    expect(buildUpiPayUri({ vpa: 'shop@paytm' })).toBe(
      'upi://pay?pa=shop%40paytm&cu=INR',
    );
    expect(buildUpiPayUri({ vpa: 'shop@paytm', amountPaise: 0, note: '  ' })).toBe(
      'upi://pay?pa=shop%40paytm&cu=INR',
    );
  });

  it('truncates overlong payee names and notes instead of failing', () => {
    const uri = buildUpiPayUri({
      vpa: 'shop@paytm',
      payeeName: 'x'.repeat(80),
      note: 'y'.repeat(120),
    });
    const params = new URLSearchParams(uri.split('?')[1]!);
    expect(params.get('pn')).toHaveLength(50);
    expect(params.get('tn')).toHaveLength(80);
  });
});
