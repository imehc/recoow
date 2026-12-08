import { describe, it, expect } from 'vitest';
import { parseCloudJSON, parseExactJSON } from './api.js';
import {
  amountCents,
  calculateBillPricingDraft,
  discountRateFraction,
  decimalAmount,
  createDraft,
  editedSnapshot,
  freezeWrite,
  resolveWrite,
  newSnapshot,
} from './record-editor.js';
import type { Row } from './generated/api/models/Row.js';

describe('online record editing', () => {
  it('retains unknown fields, numeric precision, nulls, missing fields and unedited timestamps', () => {
    const original = parseExactJSON(
      '{"id":"tag","created_at":1000,"updated_at":1000,"name":"old","note":null,"unknown":{"amount":9007199254740993,"accountId":"opaque"}}',
    ) as Record<string, unknown>;
    const initial = createDraft('diary_tags', original),
      draft = createDraft('diary_tags', original);
    draft.name.text = 'edited';
    const snapshot = editedSnapshot('diary_tags', original, draft, initial);
    const row: Row = {
      table: 'diary_tags',
      id: 'tag',
      version: 9007199254740991,
      updatedAtMs: 1000,
      deviceId: 'd',
      snapshot: original,
    };
    const write = freezeWrite('diary_tags', 'tag', 'g', row, snapshot, 'PUT', 2000, 'fixed');
    expect(write.body).toContain('9007199254740993');
    expect(write.body).toContain('"accountId":"opaque"');
    const payload = parseCloudJSON(write.body) as { snapshot: Record<string, unknown> };
    expect(payload.snapshot).toMatchObject({ name: 'edited', note: null, created_at: 1000 });
    expect(original.name).toBe('old');
    expect(Object.hasOwn(payload.snapshot, 'deleted_at')).toBe(false);
  });
  it('uses exact integer cents and rejects unsupported precision and overflow', () => {
    expect(amountCents('90071992547409.93').value).toBe('9007199254740993');
    expect(decimalAmount(amountCents('90071992547409.93'))).toBe('90071992547409.93');
    for (const value of ['1.001', '-1', '1e5', '92233720368547758.08'])
      expect(() => amountCents(value)).toThrow();
  });
  it('freezes the request body and creates a new confirmation retaining the original base and content', () => {
    const snapshot = { id: 'tag', name: 'local', future: null };
    const row: Row = {
      table: 'diary_tags',
      id: 'tag',
      version: 2,
      updatedAtMs: 1000,
      deviceId: 'd',
    };
    const frozen = freezeWrite('diary_tags', 'tag', 'g', row, snapshot, 'PUT', 2000, 'first');
    snapshot.name = 'later';
    row.version = 99;
    expect(frozen.body).toContain('"name":"local"');
    const confirmed = parseCloudJSON(
      resolveWrite(frozen, 'remote', 5, 'confirmation').body,
    ) as Record<string, unknown>;
    expect(confirmed).toMatchObject({
      mutationId: 'confirmation',
      baseVersion: 2,
      expectedVersion: 5,
      resolution: 'remote',
      updatedAtMs: 2000,
      snapshot: { name: 'local' },
    });
    expect(frozen.body).not.toContain('resolution');
  });
  it('validates bill settlement amounts and stored-value dependencies without rewriting old content', () => {
    const original = newSnapshot('bills', 'bill', 1000);
    const draft = createDraft('bills', original),
      initial = createDraft('bills', original);
    draft.title.text = 'Bill';
    draft.original_amount_cents.text = '10.00';
    draft.discount_amount_cents.text = '2.00';
    draft.final_amount_cents.text = '8.00';
    expect(
      editedSnapshot('bills', original, draft, initial, true).final_amount_cents,
    ).toMatchObject({ value: '800' });
    draft.final_amount_cents.text = '9.00';
    expect(() => editedSnapshot('bills', original, draft, initial, true)).toThrow(
      'amount_consistency',
    );
    draft.transaction_type.text = 'storedValueUse';
    expect(() => editedSnapshot('bills', original, draft, initial, true)).toThrow('required');
  });
  it('keeps saved tag references and writes new tag objects compatible with mobile clients', () => {
    const original = {
      ...newSnapshot('diary_entries', 'diary', 1000),
      title: 'Diary',
      tags_json: '[{"key":"t","value":"Saved","future":9007199254740993}]',
    };
    const draft = createDraft('diary_entries', original),
      initial = createDraft('diary_entries', original);
    draft.content.text = 'Edited';
    expect(editedSnapshot('diary_entries', original, draft, initial).tags_json).toBe(
      original.tags_json,
    );
    draft.tags_json.text = '["wrong"]';
    expect(() => editedSnapshot('diary_entries', original, draft, initial)).toThrow('tags');
  });
});

describe('bill quantity pricing', () => {
  it('accepts only discount rates from zero through ten', () => {
    for (const [input, expected] of [
      ['0', 0n],
      ['10', 6000n],
      ['10.00', 6000n],
      ['8.8', 5280n],
      ['8.8折', 5280n],
      ['.5', 300n],
      [' 8.8 ', 5280n],
    ] as const) {
      const rate = discountRateFraction(input)!;
      expect((6000n * rate.numerator) / rate.denominator).toBe(expected);
    }
    for (const input of [
      '',
      '-1',
      '-0.1',
      '10.01',
      '88',
      '100',
      '88%',
      '8.8%',
      '1e1',
      '8abc',
      '1,0',
      '10.000000000000000000000000000000000000001',
    ]) {
      expect(discountRateFraction(input), input).toBeNull();
    }
  });
  it('calculates each pricing mode, rejects invalid rates and never persists the input field', () => {
    for (const mode of ['totalDiscount', 'unitPrice']) {
      const original = newSnapshot('bills', 'bill', 1000);
      const initial = createDraft('bills', original);
      let draft = createDraft('bills', original);
      const edit = (key: string, value: string) => {
        draft[key] = { text: value, mode: 'value' };
        draft = calculateBillPricingDraft(draft, key);
      };
      draft.title.text = 'Three items';
      edit('original_unit_price_cents', '20');
      edit('quantity', '3');
      edit('pricing_mode', mode);
      for (const [rate, final] of [
        ['0', '0.00'],
        ['10', '60.00'],
        ['8.8', '52.80'],
      ]) {
        edit('discount_rate', rate);
        expect(draft.final_amount_cents.text).toBe(final);
        expect(draft.pricing_mode.text).toBe(mode);
        const saved = editedSnapshot('bills', original, draft, initial, true);
        expect(Object.hasOwn(saved, 'discount_rate')).toBe(false);
      }
      for (const rate of ['-1', '10.01', '88', '88%']) {
        edit('discount_rate', rate);
        expect(draft.final_amount_cents.text).toBe('');
        expect(() => editedSnapshot('bills', original, draft, initial, true)).toThrow('rate');
        edit('discount_rate', '8.8');
        expect(draft.final_amount_cents.text).toBe('52.80');
      }
      edit('quantity', '4');
      expect(draft.final_amount_cents.text).toBe(mode === 'unitPrice' ? '70.40' : '72.80');
      edit('final_amount_cents', '60');
      expect(draft.pricing_mode.text).toBe('totalDiscount');
      expect(draft.discount_rate.text).toBe('7.5');
    }
  });
  it('truncates a whole-bill rate after multiplication and a unit rate before multiplication', () => {
    for (const mode of ['totalDiscount', 'unitPrice']) {
      let draft = createDraft('bills', newSnapshot('bills', 'bill', 1000));
      for (const [key, value] of [
        ['original_unit_price_cents', '0.01'],
        ['quantity', '3'],
        ['pricing_mode', mode],
        ['discount_rate', '9'],
      ]) {
        draft[key] = { text: value, mode: 'value' };
        draft = calculateBillPricingDraft(draft, key);
      }
      expect(draft.final_amount_cents.text).toBe(mode === 'unitPrice' ? '0.00' : '0.02');
    }
  });
  it('preserves exact legacy totals when a displayed rate is rounded and remains unedited', () => {
    const original = {
      ...newSnapshot('bills', 'bill', 1000),
      title: 'Legacy',
      quantity: 3,
      original_amount_cents: 6001,
      discount_amount_cents: 1101,
      final_amount_cents: 4900,
    };
    const initial = createDraft('bills', original);
    const draft = createDraft('bills', original);
    expect(draft.discount_rate.text).toBe('8.16');
    draft.title.text = 'Renamed';
    const saved = editedSnapshot('bills', original, draft, initial);
    expect(saved.final_amount_cents).toBe(4900);
    expect(saved.original_amount_cents).toBe(6001);
    expect(Object.hasOwn(saved, 'discount_rate')).toBe(false);
  });

  it('defaults to whole-bill discount and links prices without changing quantity', () => {
    const original = newSnapshot('bills', 'bill', 1000);
    const initial = createDraft('bills', original);
    let draft = createDraft('bills', original);
    const edit = (key: string, value: string) => {
      draft[key] = { text: value, mode: 'value' };
      draft = calculateBillPricingDraft(draft, key);
    };
    expect(draft.quantity.text).toBe('1');
    expect(draft.pricing_mode.text).toBe('totalDiscount');
    draft.title.text = 'Three items';
    edit('original_unit_price_cents', '20');
    edit('quantity', '3');
    edit('discount_amount_cents', '10');
    expect(draft.final_amount_cents.text).toBe('50.00');
    edit('final_amount_cents', '49');
    expect(draft.discount_amount_cents.text).toBe('11.00');
    const saved = editedSnapshot('bills', original, draft, initial, true);
    expect(String(saved.quantity)).toBe('3');
    expect(saved.unit_price_cents).toBeNull();
    expect(String(saved.final_amount_cents)).toBe('4900');
    expect(saved.pricing_mode).toBe('totalDiscount');
    draft = createDraft('bills', saved);
    edit('quantity', '4');
    expect(draft.final_amount_cents.text).toBe('69.00');
    edit('original_unit_price_cents', '30');
    expect(draft.final_amount_cents.text).toBe('109.00');
    expect(draft.quantity.text).toBe('4');
  });
  it('keeps unit prices and switches direct total edits to whole-bill discount', () => {
    let draft = createDraft('bills', newSnapshot('bills', 'bill', 1000));
    const edit = (key: string, value: string) => {
      draft[key] = { text: value, mode: 'value' };
      draft = calculateBillPricingDraft(draft, key);
    };
    edit('original_unit_price_cents', '20');
    edit('quantity', '3');
    edit('pricing_mode', 'unitPrice');
    expect(draft.unit_price_cents.text).toBe('20.00');
    edit('unit_price_cents', '18');
    expect(draft.final_amount_cents.text).toBe('54.00');
    edit('original_unit_price_cents', '30');
    expect(draft.final_amount_cents.text).toBe('54.00');
    edit('quantity', '4');
    expect(draft.final_amount_cents.text).toBe('72.00');
    edit('quantity', '3');
    edit('final_amount_cents', '50');
    expect(draft.pricing_mode.text).toBe('totalDiscount');
    expect(draft.discount_amount_cents.text).toBe('40.00');
    expect(draft.quantity.text).toBe('3');
    edit('pricing_mode', 'unitPrice');
    expect(draft.unit_price_cents.text).toBe('');
    expect(draft.final_amount_cents.text).toBe('');
    edit('unit_price_cents', '18');
    expect(draft.final_amount_cents.text).toBe('54.00');
    edit('pricing_mode', 'totalDiscount');
    expect(draft.final_amount_cents.text).toBe('54.00');
  });
  it('preserves legacy totals and rejects invalid quantities and multiplication overflow', () => {
    const original = {
      ...newSnapshot('bills', 'bill', 1000),
      title: 'Legacy',
      original_amount_cents: 2000,
      discount_amount_cents: 200,
      final_amount_cents: 1800,
    };
    const initial = createDraft('bills', original);
    const draft = createDraft('bills', original);
    draft.title.text = 'Renamed';
    expect(editedSnapshot('bills', original, draft, initial).final_amount_cents).toBe(1800);
    for (const invalid of ['0', '-1', '1.5', '9223372036854775808']) {
      draft.quantity.text = invalid;
      expect(() => editedSnapshot('bills', original, draft, initial)).toThrow();
    }
    draft.quantity.text = '2';
    draft.original_unit_price_cents.text = '92233720368547758.07';
    expect(() => editedSnapshot('bills', original, draft, initial)).toThrow('amount');
  });
});
