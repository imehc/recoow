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
  it('supports one-shot discount rates, reverse rates, and never persists the input field', () => {
    const original = newSnapshot('bills', 'bill', 1000);
    const initial = createDraft('bills', original);
    let draft = createDraft('bills', original);
    const edit = (key: string, value: string) => {
      draft[key] = { text: value, mode: 'value' };
      draft = calculateBillPricingDraft(draft, key);
    };
    draft.title.text = 'Three items';
    edit('quantity', '3');
    edit('original_unit_price_cents', '20');
    for (const [rate, final] of [
      ['0', '0.00'],
      ['10', '60.00'],
      ['8.8', '52.80'],
    ]) {
      edit('discount_rate', rate);
      expect(draft.final_amount_cents.text).toBe(final);
      const saved = editedSnapshot('bills', original, draft, initial, true);
      expect(Object.hasOwn(saved, 'discount_rate')).toBe(false);
    }
    for (const rate of ['-1', '10.01', '88', '88%']) {
      edit('discount_rate', rate);
      expect(() => editedSnapshot('bills', original, draft, initial, true)).toThrow('rate');
    }
    edit('discount_rate', '');
    expect(draft.final_amount_cents.text).toBe('52.80');
    edit('quantity', '4');
    expect(draft.final_amount_cents.text).toBe('72.80');

    // 仅填实付 + 折扣反算原价与优惠。
    draft = createDraft('bills', original);
    draft.title.text = 'Reverse rate';
    edit('final_amount_cents', '80');
    edit('discount_rate', '8');
    expect(draft.original_amount_cents.text).toBe('100.00');
    expect(draft.discount_amount_cents.text).toBe('20.00');
    const savedReverse = editedSnapshot('bills', original, draft, initial, true);
    expect(String(savedReverse.original_amount_cents)).toBe('10000');
    expect(String(savedReverse.discount_amount_cents)).toBe('2000');
    expect(String(savedReverse.final_amount_cents)).toBe('8000');
  });
  it('truncates forward discount rate downward to cents', () => {
    let draft = createDraft('bills', newSnapshot('bills', 'bill', 1000));
    for (const [key, value] of [
      ['quantity', '3'],
      ['original_unit_price_cents', '0.01'],
      ['discount_rate', '9'],
    ]) {
      draft[key] = { text: value, mode: 'value' };
      draft = calculateBillPricingDraft(draft, key);
    }
    expect(draft.final_amount_cents.text).toBe('0.02');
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
    expect(draft.original_unit_price_cents.text).toBe('');
    draft.title.text = 'Renamed';
    const saved = editedSnapshot('bills', original, draft, initial);
    expect(saved.final_amount_cents).toBe(4900);
    expect(saved.original_amount_cents).toBe(6001);
    expect(Object.hasOwn(saved, 'discount_rate')).toBe(false);
  });

  it('supports single-step paid entry, whole-bill coupons, unit scaling, non-divisible bundles, and explicit reverse quantity', () => {
    const original = newSnapshot('bills', 'bill', 1000);
    const initial = createDraft('bills', original);
    let draft = createDraft('bills', original);
    const edit = (key: string, value: string) => {
      draft[key] = { text: value, mode: 'value' };
      draft = calculateBillPricingDraft(draft, key);
    };
    // 1. 单件直接填实付即可保存；先填实付 35 再补原价 "4" -> "40" 不清空数量。
    draft.title.text = 'Coffee';
    edit('final_amount_cents', '35');
    const savedPaidOnly = editedSnapshot('bills', original, draft, initial, true);
    expect(String(savedPaidOnly.original_amount_cents)).toBe('3500');
    expect(String(savedPaidOnly.discount_amount_cents)).toBe('0');
    expect(String(savedPaidOnly.final_amount_cents)).toBe('3500');
    edit('original_amount_cents', '4');
    expect(draft.quantity.text).toBe('1');
    expect(draft.final_amount_cents.text).toBe('35');
    edit('original_amount_cents', '40');
    expect(draft.discount_amount_cents.text).toBe('5.00');
    // 清空优惠为 0 且可正常保存。
    edit('discount_amount_cents', '');
    expect(draft.final_amount_cents.text).toBe('40.00');
    const savedNoDisc = editedSnapshot('bills', original, draft, initial, true);
    expect(String(savedNoDisc.discount_amount_cents)).toBe('0');

    // 2. 多件整单优惠与折后单价缩放，以及多位数逐字输入不毁优惠。
    draft = createDraft('bills', original);
    draft.title.text = 'Three items';
    edit('quantity', '3');
    edit('original_unit_price_cents', '20');
    edit('discount_amount_cents', '10');
    expect(draft.final_amount_cents.text).toBe('50.00');
    edit('final_amount_cents', '49');
    expect(draft.discount_amount_cents.text).toBe('11.00');
    const savedWhole = editedSnapshot('bills', original, draft, initial, true);
    expect(String(savedWhole.quantity)).toBe('3');
    expect(savedWhole.unit_price_cents).toBeNull();
    expect(String(savedWhole.final_amount_cents)).toBe('4900');
    expect(savedWhole.pricing_mode).toBe('totalDiscount');
    // 重开后按原单价 + 整单优惠改数量。
    draft = createDraft('bills', savedWhole);
    edit('quantity', '4');
    expect(draft.final_amount_cents.text).toBe('69.00');
    edit('original_unit_price_cents', '30');
    // 优惠优先级最低：改原单价只保留实付，优惠随差额重算。
    expect(draft.final_amount_cents.text).toBe('69.00');
    expect(draft.discount_amount_cents.text).toBe('51.00');

    // 按折后单价输入并改数量缩放，落库 unitPrice。
    draft = createDraft('bills', original);
    draft.title.text = 'Discounted unit';
    edit('quantity', '3');
    edit('original_unit_price_cents', '20');
    edit('unit_price_cents', '18');
    expect(draft.final_amount_cents.text).toBe('54.00');
    expect(draft.discount_amount_cents.text).toBe('6.00');
    edit('quantity', '4');
    expect(draft.final_amount_cents.text).toBe('72.00');
    const savedUnit = editedSnapshot('bills', original, draft, initial, true);
    expect(savedUnit.pricing_mode).toBe('unitPrice');
    expect(String(savedUnit.unit_price_cents)).toBe('1800');

    // 原单价为空时逐字输入多位数折后单价（"2" -> "25"）不毁优惠。
    draft = createDraft('bills', original);
    draft.title.text = 'Typing unit';
    edit('quantity', '2');
    edit('discount_amount_cents', '10');
    edit('unit_price_cents', '2');
    edit('unit_price_cents', '25');
    expect(draft.discount_amount_cents.text).toBe('10');
    expect(draft.original_amount_cents.text).toBe('60.00');
    expect(draft.original_unit_price_cents.text).toBe('30.00');

    // 3. 不可整除打包价（3 件共 ¥50）直接保存，单价落库 null。
    draft = createDraft('bills', original);
    draft.title.text = 'Bundle';
    edit('quantity', '3');
    edit('final_amount_cents', '50');
    const savedBundle = editedSnapshot('bills', original, draft, initial, true);
    expect(String(savedBundle.quantity)).toBe('3');
    expect(String(savedBundle.original_amount_cents)).toBe('5000');
    expect(String(savedBundle.final_amount_cents)).toBe('5000');
    expect(savedBundle.original_unit_price_cents).toBeNull();
    expect(savedBundle.unit_price_cents).toBeNull();

    // 4. 实付 + 优惠改数量反算原单价；清空数量后输入多位数单价反算数量。
    draft = createDraft('bills', original);
    draft.title.text = 'Reverse';
    edit('final_amount_cents', '50');
    edit('discount_amount_cents', '10');
    edit('quantity', '3');
    expect(draft.original_unit_price_cents.text).toBe('20.00');
    edit('quantity', '');
    edit('original_unit_price_cents', '2');
    expect(draft.quantity.text).toBe('30');
    edit('original_unit_price_cents', '20');
    expect(draft.quantity.text).toBe('3');
    edit('original_unit_price_cents', '25');
    expect(draft.quantity.text).toBe('');
    expect(() => editedSnapshot('bills', original, draft, initial, true)).toThrow(
      'quantity_not_divisible',
    );

    // 5. 非支出（收入）填金额与单价不写入 unit_price_cents，从支出切换继承实付。
    draft = createDraft('bills', original);
    draft.title.text = 'Income';
    edit('transaction_type', 'income');
    edit('final_amount_cents', '100');
    const savedIncome = editedSnapshot('bills', original, draft, initial, true);
    expect(String(savedIncome.original_amount_cents)).toBe('10000');
    expect(String(savedIncome.final_amount_cents)).toBe('10000');
    expect(String(savedIncome.original_unit_price_cents)).toBe('10000');
    expect(savedIncome.unit_price_cents).toBeNull();

    // 敲小数点中间态（"12."）不闪空联动字段；异常单价禁止静默保存（回归 F1）。
    draft = createDraft('bills', original);
    draft.title.text = 'Mid decimal';
    edit('quantity', '2');
    edit('original_unit_price_cents', '12.');
    expect(draft.original_amount_cents.text).toBe('24.00');
    edit('original_unit_price_cents', '12.345');
    expect(() => editedSnapshot('bills', original, draft, initial, true)).toThrow();

    // 清空原价清理自动推导的实付或优惠（回归 F2）。
    draft = createDraft('bills', original);
    draft.title.text = 'Clear original';
    edit('original_amount_cents', '100');
    edit('original_amount_cents', '');
    expect(draft.final_amount_cents.text).toBe('');
    expect(() => editedSnapshot('bills', original, draft, initial, true)).toThrow();
    draft = createDraft('bills', original);
    draft.title.text = 'Clear original keep paid';
    edit('original_amount_cents', '100');
    edit('final_amount_cents', '80');
    edit('original_amount_cents', '');
    expect(draft.discount_amount_cents.text).toBe('');
    expect(String(editedSnapshot('bills', original, draft, initial, true).final_amount_cents)).toBe(
      '8000',
    );

    // 仅填折后单价时改数量不产出过时原单价；反向折扣后改数量同步重算原价（回归 F3）。
    draft = createDraft('bills', original);
    draft.title.text = 'Unit rescale';
    edit('quantity', '3');
    edit('unit_price_cents', '20');
    edit('quantity', '2');
    expect(draft.original_unit_price_cents.text).toBe('');
    expect(draft.final_amount_cents.text).toBe('40.00');
    draft = createDraft('bills', original);
    draft.title.text = 'Reverse rate rescale';
    edit('quantity', '2');
    edit('unit_price_cents', '40');
    edit('discount_rate', '8');
    edit('quantity', '3');
    expect(draft.final_amount_cents.text).toBe('120.00');
    expect(draft.original_amount_cents.text).toBe('150.00');

    // 反算数量后改其他字段即退出反算数量态（回归 F4）。
    draft = createDraft('bills', original);
    draft.title.text = 'Exit reverse qty';
    edit('final_amount_cents', '60');
    edit('quantity', '');
    edit('unit_price_cents', '20');
    edit('final_amount_cents', '50');
    edit('unit_price_cents', '18');
    expect(draft.quantity.text).toBe('3');
    expect(draft.final_amount_cents.text).toBe('54.00');
  });
  it('keeps discount lowest priority with recency and placeholders instead of mirroring prices', () => {
    const original = newSnapshot('bills', 'bill', 1000);
    const initial = createDraft('bills', original);
    let state = createDraft('bills', original);
    const reset = () => {
      state = createDraft('bills', original);
      state.title.text = 'Edited';
    };
    const edit = (key: string, value: string) => {
      state = { ...state, [key]: { text: value, mode: 'value' } };
      state = calculateBillPricingDraft(state, key);
      return state;
    };
    reset();

    // 只填原价时实付保持空占位，不自动镜像；再填实付自动算优惠。
    let draft = edit('original_amount_cents', '100');
    expect(draft.final_amount_cents.text).toBe('');
    expect(draft.discount_amount_cents.text).toBe('');
    const originalOnlySaved = editedSnapshot('bills', original, draft, initial, true);
    expect(String(originalOnlySaved.original_amount_cents)).toBe('10000');
    expect(String(originalOnlySaved.discount_amount_cents)).toBe('0');
    expect(String(originalOnlySaved.final_amount_cents)).toBe('10000');
    draft = edit('final_amount_cents', '80');
    expect(draft.discount_amount_cents.text).toBe('20.00');

    // 优惠优先级最低：改优惠时保留最近输入的一侧，重算更久未输入的一侧。
    edit('final_amount_cents', '70');
    draft = edit('discount_amount_cents', '10');
    expect(draft.final_amount_cents.text).toBe('70');
    expect(draft.original_amount_cents.text).toBe('80.00');
    edit('original_amount_cents', '90');
    draft = edit('discount_amount_cents', '10');
    expect(draft.original_amount_cents.text).toBe('90');
    expect(draft.final_amount_cents.text).toBe('80.00');

    // 先填实付再改优惠：反算原价；先填原价再改优惠：反算实付。
    reset();
    edit('final_amount_cents', '80');
    draft = edit('discount_amount_cents', '10');
    expect(draft.original_amount_cents.text).toBe('90.00');
    reset();
    edit('original_amount_cents', '100');
    draft = edit('discount_amount_cents', '10');
    expect(draft.final_amount_cents.text).toBe('90.00');

    // 清空优惠视为 0，保留最近输入的一侧并同步另一侧。
    edit('final_amount_cents', '80');
    edit('original_amount_cents', '100');
    draft = edit('discount_amount_cents', '');
    expect(draft.original_amount_cents.text).toBe('100');
    expect(draft.final_amount_cents.text).toBe('100.00');

    // 清空原价/实付保留另一侧并清空优惠；只填原价时实付默认同原价保存。
    reset();
    edit('original_amount_cents', '100');
    edit('final_amount_cents', '80');
    draft = edit('final_amount_cents', '');
    expect(draft.original_amount_cents.text).toBe('100');
    expect(draft.discount_amount_cents.text).toBe('');
    const clearedFinalSaved = editedSnapshot('bills', original, draft, initial, true);
    expect(String(clearedFinalSaved.original_amount_cents)).toBe('10000');
    expect(String(clearedFinalSaved.discount_amount_cents)).toBe('0');
    expect(String(clearedFinalSaved.final_amount_cents)).toBe('10000');
    edit('final_amount_cents', '60');
    draft = edit('original_amount_cents', '');
    expect(draft.final_amount_cents.text).toBe('60');
    expect(draft.discount_amount_cents.text).toBe('');
    const clearedOriginalSaved = editedSnapshot('bills', original, draft, initial, true);
    expect(String(clearedOriginalSaved.original_amount_cents)).toBe('6000');
    expect(String(clearedOriginalSaved.discount_amount_cents)).toBe('0');
    expect(String(clearedOriginalSaved.final_amount_cents)).toBe('6000');

    // 两价格都为空时优惠先待定，填任一侧价格后再联动。
    reset();
    draft = edit('discount_amount_cents', '15');
    expect(draft.original_amount_cents.text).toBe('');
    expect(draft.final_amount_cents.text).toBe('');
    draft = edit('original_amount_cents', '100');
    expect(draft.final_amount_cents.text).toBe('85.00');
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
    let draft = createDraft('bills', original);
    draft.title.text = 'Renamed';
    expect(editedSnapshot('bills', original, draft, initial).final_amount_cents).toBe(1800);
    for (const invalid of ['0', '-1', '1.5', '9223372036854775808']) {
      draft.quantity.text = invalid;
      expect(() => editedSnapshot('bills', original, draft, initial)).toThrow();
    }
    draft = createDraft('bills', original);
    draft.quantity = { text: '2', mode: 'value' };
    draft = calculateBillPricingDraft(draft, 'quantity');
    draft.original_unit_price_cents = { text: '92233720368547758.07', mode: 'value' };
    draft = calculateBillPricingDraft(draft, 'original_unit_price_cents');
    expect(() => editedSnapshot('bills', original, draft, initial)).toThrow('amount_overflow');
  });
});
