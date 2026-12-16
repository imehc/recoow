import { LosslessNumber, isLosslessNumber, stringify } from 'lossless-json';
import { entity, integer } from './format.js';
import { parseCloudJSON, parseExactJSON, serializeCloudJSON } from './api.js';
import type { Row } from './generated/api/models/Row.js';
import type { RecordMutation } from './generated/api/models/RecordMutation.js';
import type { RecordDeletion } from './generated/api/models/RecordDeletion.js';

export const editableTables = ['bills', 'diary_entries', 'stored_items', 'diary_tags'];
export interface EditorField {
  name: string;
  type: string;
  format: string;
  editable?: boolean;
  required?: boolean;
  nullable?: boolean;
  default?: unknown;
  enumValues?: readonly string[];
  group?: string;
}
export interface FieldDraft {
  text: string;
  mode: 'value' | 'null' | 'missing';
}
export type Draft = Record<string, FieldDraft>;
export type WriteMethod = 'POST' | 'PUT' | 'DELETE';
export interface FrozenWrite {
  table: string;
  id: string;
  method: WriteMethod;
  body: string;
}
export const editorFields = (table: string) =>
  (entity(table)?.fields as readonly EditorField[] | undefined)?.filter(
    (field) => field.editable,
  ) ?? [];

export function decimalAmount(value: unknown): string {
  const cents = integer(value);
  if (cents === null) return '';
  const absolute = cents < 0n ? -cents : cents;
  return `${cents < 0n ? '-' : ''}${absolute / 100n}.${String(absolute % 100n).padStart(2, '0')}`;
}
export function amountCents(text: string): LosslessNumber {
  const sanitized = text.trim().replaceAll(',', '').replaceAll('¥', '');
  if (!/^(?:\d+(?:\.\d{0,2})?|\.\d{1,2})$/.test(sanitized)) throw new Error('amount');
  const [whole = '', fraction = ''] = sanitized.split('.');
  const cents = BigInt(whole || '0') * 100n + BigInt(fraction.padEnd(2, '0'));
  if (cents < 0n || cents > 9223372036854775807n) throw new Error('amount');
  return new LosslessNumber(String(cents));
}
export function discountRateFraction(
  text: string,
): { numerator: bigint; denominator: bigint } | null {
  const input = text.replaceAll('折', '').trim();
  if (input.length > 80 || !/^(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$/.test(input)) return null;
  const [whole, fraction = ''] = input.split('.');
  const numerator = BigInt((whole || '0') + fraction);
  const denominator = 10n ** BigInt(fraction.length + 1);
  return numerator <= denominator ? { numerator, denominator } : null;
}
function discountRateInput(original: bigint | null, final: bigint | null): string {
  if (original === null || original <= 0n || final === null || final < 0n || final >= original)
    return '';
  return decimalAmount(new LosslessNumber(String((final * 1000n) / original)))
    .replace(/0+$/, '')
    .replace(/\.$/, '');
}
export function dateTimeText(value: unknown): string {
  const timestamp = integer(value);
  if (timestamp === null || timestamp <= 0n || timestamp > 8640000000000000n) return '';
  const date = new Date(Number(timestamp));
  const pad = (value: number, length = 2) => String(value).padStart(length, '0');
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}.${pad(date.getMilliseconds(), 3)}`;
}
export function fieldText(field: EditorField, value: unknown): string {
  if (value == null) return '';
  if (field.format === 'amount_cents') return decimalAmount(value);
  if (field.format === 'ts_ms') return dateTimeText(value);
  if (isLosslessNumber(value)) return value.value;
  return typeof value === 'string'
    ? value
    : typeof value === 'object'
      ? (stringify(value) ?? '')
      : String(value);
}
export function createDraft(table: string, snapshot: Record<string, unknown>): Draft {
  const isFreshBill =
    table === 'bills' &&
    (integer(snapshot.original_amount_cents) ?? 0n) === 0n &&
    (integer(snapshot.discount_amount_cents) ?? 0n) === 0n &&
    (integer(snapshot.final_amount_cents) ?? 0n) === 0n &&
    snapshot.original_unit_price_cents == null &&
    snapshot.unit_price_cents == null;
  let originalByUnit = false;
  let paidByUnit = false;
  if (table === 'bills') {
    const quantity = integer(snapshot.quantity) ?? 1n;
    const expense = snapshot.transaction_type === 'expense';
    const origTotal = integer(snapshot.original_amount_cents);
    const finalTotal = integer(snapshot.final_amount_cents);
    const exactDiv = (total: bigint | null) =>
      total !== null && quantity > 0n && total % quantity === 0n
        ? new LosslessNumber(String(total / quantity))
        : null;
    const savedOrigUnit = integer(snapshot.original_unit_price_cents);
    const savedPaidUnit = integer(snapshot.unit_price_cents);
    const nonExpenseUnit = savedOrigUnit ?? savedPaidUnit;
    const resolvedOrigUnit = expense
      ? savedOrigUnit !== null && origTotal !== null && savedOrigUnit * quantity === origTotal
        ? new LosslessNumber(String(savedOrigUnit))
        : exactDiv(origTotal)
      : nonExpenseUnit !== null && finalTotal !== null && nonExpenseUnit * quantity === finalTotal
        ? new LosslessNumber(String(nonExpenseUnit))
        : exactDiv(finalTotal);
    const resolvedPaidUnit = expense
      ? savedPaidUnit !== null && finalTotal !== null && savedPaidUnit * quantity === finalTotal
        ? new LosslessNumber(String(savedPaidUnit))
        : exactDiv(finalTotal)
      : null;
    originalByUnit =
      !isFreshBill &&
      expense &&
      quantity > 1n &&
      savedOrigUnit !== null &&
      origTotal !== null &&
      savedOrigUnit * quantity === origTotal;
    paidByUnit =
      !isFreshBill &&
      quantity > 1n &&
      (expense
        ? snapshot.pricing_mode === 'unitPrice' &&
          savedPaidUnit !== null &&
          finalTotal !== null &&
          savedPaidUnit * quantity === finalTotal
        : nonExpenseUnit !== null &&
          finalTotal !== null &&
          nonExpenseUnit * quantity === finalTotal);
    snapshot = {
      ...snapshot,
      quantity: snapshot.quantity ?? 1,
      pricing_mode: snapshot.pricing_mode ?? 'totalDiscount',
      original_unit_price_cents: isFreshBill ? null : resolvedOrigUnit,
      unit_price_cents: isFreshBill ? null : resolvedPaidUnit,
    };
  }
  const draft: Draft = Object.fromEntries(
    editorFields(table).map((field) => [
      field.name,
      {
        text: fieldText(field, snapshot[field.name]),
        mode: Object.hasOwn(snapshot, field.name)
          ? snapshot[field.name] === null
            ? 'null'
            : 'value'
          : 'missing',
      },
    ]),
  );
  if (table === 'bills') {
    const expense = draft.transaction_type.text === 'expense';
    const discountCents = integer(snapshot.discount_amount_cents) ?? 0n;
    if (isFreshBill) {
      for (const key of [
        'original_amount_cents',
        'original_unit_price_cents',
        'discount_amount_cents',
        'unit_price_cents',
        'final_amount_cents',
      ])
        draft[key] = { text: '', mode: 'value' };
    } else if (expense && discountCents === 0n) {
      draft.discount_amount_cents = { text: '', mode: 'value' };
    }
    // 折扣及联动来源标记只用于编辑计算，不作为协议字段写入快照。
    draft.discount_rate = {
      text:
        !isFreshBill && expense
          ? discountRateInput(
              integer(snapshot.original_amount_cents),
              integer(snapshot.final_amount_cents),
            )
          : '',
      mode: 'value',
    };
    draft._original_entered = { text: !isFreshBill && expense ? '1' : '0', mode: 'value' };
    draft._discount_entered = {
      text: !isFreshBill && expense && discountCents > 0n && !paidByUnit ? '1' : '0',
      mode: 'value',
    };
    draft._final_entered = {
      text: !isFreshBill && (!expense || paidByUnit || discountCents === 0n) ? '1' : '0',
      mode: 'value',
    };
    draft._original_basis = { text: originalByUnit ? 'unit' : 'total', mode: 'value' };
    draft._paid_basis = { text: paidByUnit ? 'unit' : 'total', mode: 'value' };
    draft._quantity_derived = { text: '0', mode: 'value' };
    draft._pricing_error = { text: '', mode: 'value' };
    draft._last_price = {
      text:
        !isFreshBill && expense
          ? (draft.original_amount_cents?.text ?? '').trim() !== ''
            ? 'original'
            : (draft.final_amount_cents?.text ?? '').trim() !== ''
              ? 'final'
              : ''
          : '',
      mode: 'value',
    };
    draft._discount_pending = { text: '0', mode: 'value' };
    draft._discount_pending_side = { text: '', mode: 'value' };
  }
  return draft;
}

export type BillPricingErrorKind =
  '' | 'quantity_not_divisible' | 'amount_out_of_range' | 'amount_overflow';

export function billPricingError(draft: Draft): BillPricingErrorKind {
  const value = draft._pricing_error?.text ?? '';
  return value === 'quantity_not_divisible' ||
    value === 'amount_out_of_range' ||
    value === 'amount_overflow'
    ? value
    : '';
}

const MAX_INT64 = 9223372036854775807n;

export function parseBillQuantity(text: string): bigint | null {
  const raw = text.trim();
  if (!/^[0-9]+$/.test(raw)) return null;
  const value = BigInt(raw);
  return value > 0n && value <= MAX_INT64 ? value : null;
}

function parseBillCents(text: string): bigint | null {
  const raw = text.trim();
  if (!raw) return null;
  try {
    return BigInt(amountCents(raw).value);
  } catch {
    return null;
  }
}

function approxUnitCents(total: bigint, qty: bigint): bigint | null {
  if (total < 0n || qty <= 0n || total % qty === 0n) return null;
  return (total + qty / 2n) / qty;
}

export function billShowUnitFields(draft: Draft): boolean {
  const qty = parseBillQuantity(draft.quantity?.text ?? '');
  return (
    (qty !== null && qty > 1n) ||
    (draft.quantity?.text ?? '').trim() === '' ||
    draft._quantity_derived?.text === '1'
  );
}

export function billImplicitOriginalPlaceholder(draft: Draft): string | null {
  if (draft.transaction_type?.text !== 'expense') return null;
  if (
    (draft.original_amount_cents?.text ?? '').trim() !== '' ||
    (draft.discount_amount_cents?.text ?? '').trim() !== ''
  )
    return null;
  const final = parseBillCents(draft.final_amount_cents?.text ?? '');
  return final !== null && final > 0n ? decimalAmount(new LosslessNumber(String(final))) : null;
}

export function billImplicitFinalPlaceholder(draft: Draft): string | null {
  if (draft.transaction_type?.text !== 'expense') return null;
  if (
    (draft.final_amount_cents?.text ?? '').trim() !== '' ||
    (draft.discount_amount_cents?.text ?? '').trim() !== ''
  )
    return null;
  const original = parseBillCents(draft.original_amount_cents?.text ?? '');
  return original !== null && original > 0n
    ? decimalAmount(new LosslessNumber(String(original)))
    : null;
}

export function billApproxUnit(draft: Draft, side: 'original' | 'paid'): string | null {
  const qty = parseBillQuantity(draft.quantity?.text ?? '');
  if (qty === null || qty <= 1n) return null;
  const expense = draft.transaction_type?.text === 'expense';
  if (side === 'original') {
    if (!expense) return null;
    if ((draft.original_unit_price_cents?.text ?? '').trim() !== '') return null;
    const origText = (draft.original_amount_cents?.text ?? '').trim();
    const orig =
      origText !== ''
        ? parseBillCents(origText)
        : (draft.discount_amount_cents?.text ?? '').trim() === ''
          ? parseBillCents(draft.final_amount_cents?.text ?? '')
          : null;
    if (orig === null || orig <= 0n) return null;
    const approx = approxUnitCents(orig, qty);
    return approx !== null ? decimalAmount(new LosslessNumber(String(approx))) : null;
  }
  const unitKey = expense ? 'unit_price_cents' : 'original_unit_price_cents';
  if ((draft[unitKey]?.text ?? '').trim() !== '') return null;
  const final = parseBillCents(draft.final_amount_cents?.text ?? '');
  if (final === null) return null;
  const approx = approxUnitCents(final, qty);
  return approx !== null ? decimalAmount(new LosslessNumber(String(approx))) : null;
}

export function billRateInvalid(draft: Draft): boolean {
  if (draft.transaction_type?.text !== 'expense') return false;
  const text = (draft.discount_rate?.text ?? '').trim();
  return text !== '' && !discountRateFraction(text);
}

// 统一「总价优先、单价按需展开」联动计算：
// 以 原价合计 - 优惠 = 实付合计 为唯一真相，按可见主输入来源联动单价与数量，不因不可整除阻断保存。
export function calculateBillPricingDraft(draft: Draft, changed: string): Draft {
  if (
    ![
      'quantity',
      'original_amount_cents',
      'original_unit_price_cents',
      'unit_price_cents',
      'discount_amount_cents',
      'discount_rate',
      'final_amount_cents',
      'transaction_type',
    ].includes(changed)
  )
    return draft;
  const next = Object.fromEntries(Object.entries(draft).map(([key, value]) => [key, { ...value }]));
  const set = (key: string, cents: bigint) => {
    next[key] = { text: decimalAmount(new LosslessNumber(String(cents))), mode: 'value' };
  };
  const setText = (key: string, text: string) => {
    next[key] = { text, mode: 'value' };
  };
  const clear = (key: string) => {
    next[key] = { text: '', mode: 'value' };
  };
  const flag = (key: string) => next[key]?.text === '1';
  const setFlag = (key: string, value: boolean) => setText(key, value ? '1' : '0');
  const setError = (error: BillPricingErrorKind) => setText('_pricing_error', error);
  const parseDiscount = (): bigint | null => {
    const raw = (next.discount_amount_cents?.text ?? '').trim();
    return raw === '' ? 0n : parseBillCents(raw);
  };
  const lastPrice = () => next._last_price?.text ?? '';
  const markLastPrice = (side: 'original' | 'final') => setText('_last_price', side);
  const originalCents = () => {
    const value = parseBillCents(next.original_amount_cents?.text ?? '');
    return value !== null && value > 0n ? value : null;
  };
  const finalCents = () => parseBillCents(next.final_amount_cents?.text ?? '');
  const hasOriginalText = () => (next.original_amount_cents?.text ?? '').trim() !== '';
  const hasFinalText = () => (next.final_amount_cents?.text ?? '').trim() !== '';
  const setDiscountText = (discount: bigint) => {
    setText(
      'discount_amount_cents',
      discount > 0n ? decimalAmount(new LosslessNumber(String(discount))) : '',
    );
  };
  const exactUnit = (total: bigint | null, qty: bigint | null): bigint | null =>
    total !== null && qty !== null && qty > 0n && total >= 0n && total % qty === 0n
      ? total / qty
      : null;
  const exactUnitText = (total: bigint | null, qty: bigint | null): string => {
    const unit = exactUnit(total, qty);
    return unit !== null ? decimalAmount(new LosslessNumber(String(unit))) : '';
  };
  const exactQty = (total: bigint, unit: bigint): bigint | null =>
    total > 0n && unit > 0n && total % unit === 0n ? total / unit : null;
  const effectiveOriginal = (): bigint | null => {
    if (next.transaction_type.text !== 'expense') {
      const f = parseBillCents(next.final_amount_cents.text);
      return f !== null && f > 0n ? f : null;
    }
    const origText = next.original_amount_cents.text.trim();
    if (origText !== '') {
      const o = parseBillCents(origText);
      return o !== null && o > 0n ? o : null;
    }
    if (next.discount_amount_cents.text.trim() === '') {
      const f = parseBillCents(next.final_amount_cents.text);
      return f !== null && f > 0n ? f : null;
    }
    return null;
  };
  const syncPricingMode = () => {
    const isExpense = next.transaction_type.text === 'expense';
    const qty = parseBillQuantity(next.quantity.text);
    const final = parseBillCents(next.final_amount_cents.text);
    const isUnitPaid =
      isExpense &&
      qty !== null &&
      qty > 1n &&
      next._paid_basis?.text === 'unit' &&
      exactUnit(final, qty) !== null;
    setText('pricing_mode', isUnitPaid ? 'unitPrice' : 'totalDiscount');
  };

  setError('');
  const expense = next.transaction_type.text === 'expense';

  if (changed === 'transaction_type') {
    const prevFinal = parseBillCents(draft.final_amount_cents.text);
    const qty = parseBillQuantity(next.quantity.text);
    const totalText =
      prevFinal !== null && prevFinal > 0n
        ? decimalAmount(new LosslessNumber(String(prevFinal)))
        : '';
    const unitText = exactUnitText(prevFinal !== null && prevFinal > 0n ? prevFinal : null, qty);
    setText('pricing_mode', 'totalDiscount');
    setText('original_amount_cents', totalText);
    setText('original_unit_price_cents', unitText);
    next.unit_price_cents = expense
      ? { text: unitText, mode: 'value' }
      : { text: '', mode: 'null' };
    setText('final_amount_cents', totalText);
    setText('discount_amount_cents', '');
    setText('discount_rate', '');
    setFlag('_original_entered', expense && totalText !== '');
    setFlag('_discount_entered', false);
    setFlag('_final_entered', totalText !== '');
    setText('_original_basis', 'total');
    setText('_paid_basis', 'total');
    setFlag('_quantity_derived', false);
    setText('_last_price', expense && totalText !== '' ? 'original' : '');
    setFlag('_discount_pending', false);
    setText('_discount_pending_side', '');
    return next;
  }

  const shouldReverseQty = (field: string) =>
    next.quantity.text.trim() === '' ||
    (flag('_quantity_derived') && next._reverse_qty_field?.text === field);
  const settleQuantityDerived = () => {
    if (next.quantity.text.trim() !== '') {
      setFlag('_quantity_derived', false);
      setText('_reverse_qty_field', '');
    }
  };
  const clearDerivedWhenOriginalCleared = () => {
    clear('original_amount_cents');
    clear('original_unit_price_cents');
    clear('discount_amount_cents');
    clear('discount_rate');
    setFlag('_original_entered', false);
    setFlag('_discount_entered', false);
    setFlag('_discount_pending', false);
    setText('_discount_pending_side', '');
  };
  const clearDerivedWhenFinalCleared = () => {
    clear('final_amount_cents');
    clear('unit_price_cents');
    clear('discount_amount_cents');
    clear('discount_rate');
    setFlag('_final_entered', false);
    setFlag('_discount_entered', false);
    setFlag('_discount_pending', false);
    setText('_discount_pending_side', '');
  };

  if (!expense) {
    setText('pricing_mode', 'totalDiscount');
    next.unit_price_cents = { text: '', mode: 'null' };
    clear('discount_amount_cents');
    clear('discount_rate');
    if (changed === 'quantity') {
      if (next.quantity.text.trim() === '') {
        setFlag('_quantity_derived', true);
        setText('_reverse_qty_field', '');
        return next;
      }
      const qty = parseBillQuantity(next.quantity.text);
      if (qty === null) {
        setFlag('_quantity_derived', false);
        setText('_reverse_qty_field', '');
        return next;
      }
      setFlag('_quantity_derived', false);
      setText('_reverse_qty_field', '');
      if (next._paid_basis?.text === 'unit' && next.original_unit_price_cents.text.trim() !== '') {
        const unit = parseBillCents(next.original_unit_price_cents.text);
        if (unit === null) {
          clear('final_amount_cents');
          clear('original_amount_cents');
          setError('amount_out_of_range');
        } else {
          const final = unit * qty;
          if (final > MAX_INT64) {
            clear('final_amount_cents');
            clear('original_amount_cents');
            setError('amount_overflow');
          } else {
            set('final_amount_cents', final);
            set('original_amount_cents', final);
            setFlag('_final_entered', true);
          }
        }
      } else {
        const final = parseBillCents(next.final_amount_cents.text);
        setText('original_unit_price_cents', exactUnitText(final, qty));
      }
      return next;
    }
    if (changed === 'original_unit_price_cents') {
      const text = next.original_unit_price_cents.text;
      if (shouldReverseQty('original_unit_price_cents')) {
        setText('_reverse_qty_field', 'original_unit_price_cents');
        const final = parseBillCents(next.final_amount_cents.text);
        if (text.trim() === '') {
          clear('quantity');
          setFlag('_quantity_derived', true);
          return next;
        }
        const unit = parseBillCents(text);
        const qty =
          final !== null && final > 0n && unit !== null && unit > 0n ? exactQty(final, unit) : null;
        if (qty === null) {
          clear('quantity');
          setFlag('_quantity_derived', true);
          if (final !== null && final > 0n) setError('quantity_not_divisible');
        } else {
          setText('quantity', String(qty));
          setFlag('_quantity_derived', true);
        }
        return next;
      }
      setText('_paid_basis', 'unit');
      setFlag('_quantity_derived', false);
      setText('_reverse_qty_field', '');
      if (text.trim() === '') {
        clear('final_amount_cents');
        clear('original_amount_cents');
        setFlag('_final_entered', false);
        return next;
      }
      const unit = parseBillCents(text);
      const qty = parseBillQuantity(next.quantity.text);
      if (unit === null) {
        clear('final_amount_cents');
        clear('original_amount_cents');
        setError('amount_out_of_range');
      } else if (qty !== null) {
        const final = unit * qty;
        if (final > MAX_INT64) {
          clear('final_amount_cents');
          clear('original_amount_cents');
          setError('amount_overflow');
        } else {
          set('final_amount_cents', final);
          set('original_amount_cents', final);
        }
      }
      setFlag('_final_entered', true);
      return next;
    }
    if (changed === 'final_amount_cents') {
      settleQuantityDerived();
      const final = parseBillCents(next.final_amount_cents.text);
      setText('_paid_basis', 'total');
      setFlag('_final_entered', next.final_amount_cents.text.trim() !== '');
      if (final !== null) set('original_amount_cents', final);
      else clear('original_amount_cents');
      setText(
        'original_unit_price_cents',
        exactUnitText(final, parseBillQuantity(next.quantity.text)),
      );
      return next;
    }
    return next;
  }

  // 支出账单：核心 2-输入联动函数
  const applyFromOriginal = (original: bigint, keepOriginalUnit: boolean) => {
    const qty = parseBillQuantity(next.quantity.text);
    if (!keepOriginalUnit) setText('original_unit_price_cents', exactUnitText(original, qty));
    setFlag('_original_entered', true);
    if (flag('_final_entered') && hasFinalText()) {
      const final = finalCents();
      if (final !== null && final <= original) {
        setDiscountText(original - final);
        setText('discount_rate', discountRateInput(original, final));
        setFlag('_discount_entered', false);
      } else {
        clear('discount_amount_cents');
        clear('discount_rate');
        setFlag('_discount_entered', false);
        if (final !== null) setError('amount_out_of_range');
      }
    } else if (flag('_discount_pending')) {
      // 优惠先录入且尚无价格时，按优惠待定推算实付，支持逐字输入价格。
      const discount = parseDiscount();
      if (discount !== null && discount <= original) {
        const final = original - discount;
        set('final_amount_cents', final);
        setText('unit_price_cents', exactUnitText(final, qty));
        setText('discount_rate', discountRateInput(original, final));
        setFlag('_final_entered', false);
        setText('_paid_basis', 'total');
      } else {
        clear('discount_rate');
        if (discount !== null) setError('amount_out_of_range');
      }
    } else if (hasFinalText()) {
      const final = finalCents();
      if (final !== null && final <= original) {
        setDiscountText(original - final);
        setText('discount_rate', discountRateInput(original, final));
        setFlag('_discount_entered', false);
        setFlag('_final_entered', true);
      } else {
        clear('discount_amount_cents');
        clear('discount_rate');
        setFlag('_discount_entered', false);
        if (final !== null) setError('amount_out_of_range');
      }
    } else {
      clear('discount_amount_cents');
      clear('discount_rate');
      clear('unit_price_cents');
      setFlag('_final_entered', false);
      setFlag('_discount_entered', false);
      setText('_paid_basis', 'total');
    }
  };

  const applyFromFinal = (final: bigint, keepUnitPrice: boolean) => {
    const qty = parseBillQuantity(next.quantity.text);
    if (!keepUnitPrice) setText('unit_price_cents', exactUnitText(final, qty));
    setFlag('_final_entered', true);
    if (flag('_original_entered') && hasOriginalText()) {
      const original = originalCents();
      if (original !== null && final <= original) {
        setDiscountText(original - final);
        setText('discount_rate', discountRateInput(original, final));
        setFlag('_discount_entered', false);
      } else {
        clear('discount_amount_cents');
        clear('discount_rate');
        setFlag('_discount_entered', false);
        if (original !== null) setError('amount_out_of_range');
      }
    } else if (flag('_discount_pending')) {
      const discount = parseDiscount();
      if (discount === null) return;
      const original = final + discount;
      if (original > MAX_INT64) {
        setError('amount_overflow');
      } else if (original <= 0n) {
        clear('original_amount_cents');
        clear('original_unit_price_cents');
        clear('discount_rate');
        setFlag('_original_entered', false);
        setText('_original_basis', 'total');
      } else {
        set('original_amount_cents', original);
        setText('original_unit_price_cents', exactUnitText(original, qty));
        setText('discount_rate', discountRateInput(original, final));
        setFlag('_original_entered', false);
        setText('_original_basis', 'total');
      }
    } else if (hasOriginalText()) {
      const original = originalCents();
      if (original !== null && final <= original) {
        setDiscountText(original - final);
        setText('discount_rate', discountRateInput(original, final));
        setFlag('_discount_entered', false);
      } else {
        clear('discount_amount_cents');
        clear('discount_rate');
        setFlag('_discount_entered', false);
        if (original !== null) setError('amount_out_of_range');
      }
    } else {
      clear('original_amount_cents');
      clear('original_unit_price_cents');
      clear('discount_amount_cents');
      clear('discount_rate');
      setFlag('_original_entered', false);
      setFlag('_discount_entered', false);
      setText('_original_basis', 'total');
    }
  };

  if (changed === 'original_amount_cents') {
    setText('_original_basis', 'total');
    settleQuantityDerived();
    markLastPrice('original');
    if (flag('_discount_pending')) {
      const side = next._discount_pending_side?.text ?? '';
      if (side === '') setText('_discount_pending_side', 'original');
      else if (side === 'final') {
        setFlag('_discount_pending', false);
        setText('_discount_pending_side', '');
      }
    }
    const text = next.original_amount_cents.text;
    if (text.trim() === '') {
      clearDerivedWhenOriginalCleared();
    } else {
      const original = parseBillCents(text);
      if (original === null || original <= 0n) {
        clear('original_unit_price_cents');
        clear('discount_rate');
        setFlag('_original_entered', true);
      } else {
        applyFromOriginal(original, false);
      }
    }
    syncPricingMode();
    return next;
  }

  if (changed === 'original_unit_price_cents') {
    markLastPrice('original');
    const text = next.original_unit_price_cents.text;
    if (!shouldReverseQty('original_unit_price_cents') && flag('_discount_pending')) {
      const side = next._discount_pending_side?.text ?? '';
      if (side === '') setText('_discount_pending_side', 'original');
      else if (side === 'final') {
        setFlag('_discount_pending', false);
        setText('_discount_pending_side', '');
      }
    }
    if (shouldReverseQty('original_unit_price_cents')) {
      setText('_reverse_qty_field', 'original_unit_price_cents');
      const original = effectiveOriginal();
      if (text.trim() === '') {
        clear('quantity');
        clear('unit_price_cents');
        setFlag('_quantity_derived', true);
      } else {
        const unit = parseBillCents(text);
        const qty =
          original !== null && unit !== null && unit > 0n ? exactQty(original, unit) : null;
        if (qty === null) {
          clear('quantity');
          clear('unit_price_cents');
          setFlag('_quantity_derived', true);
          if (original !== null) setError('quantity_not_divisible');
        } else {
          setText('quantity', String(qty));
          setFlag('_quantity_derived', true);
          setText(
            'unit_price_cents',
            exactUnitText(parseBillCents(next.final_amount_cents.text), qty),
          );
        }
      }
      syncPricingMode();
      return next;
    }
    setText('_original_basis', 'unit');
    setFlag('_quantity_derived', false);
    setText('_reverse_qty_field', '');
    if (text.trim() === '') {
      clearDerivedWhenOriginalCleared();
    } else {
      const unit = parseBillCents(text);
      const qty = parseBillQuantity(next.quantity.text);
      if (unit === null) {
        clear('original_amount_cents');
        clear('discount_rate');
        setFlag('_original_entered', true);
        setError('amount_out_of_range');
      } else if (qty === null) {
        setFlag('_original_entered', true);
      } else {
        const original = unit * qty;
        if (original > MAX_INT64) {
          clear('original_amount_cents');
          clear('discount_rate');
          setFlag('_original_entered', true);
          setError('amount_overflow');
        } else {
          set('original_amount_cents', original);
          if (original > 0n) applyFromOriginal(original, true);
          else {
            clear('discount_rate');
            setFlag('_original_entered', true);
          }
        }
      }
    }
    syncPricingMode();
    return next;
  }

  if (changed === 'final_amount_cents') {
    setText('_paid_basis', 'total');
    settleQuantityDerived();
    markLastPrice('final');
    if (flag('_discount_pending')) {
      const side = next._discount_pending_side?.text ?? '';
      if (side === '') setText('_discount_pending_side', 'final');
      else if (side === 'original') {
        setFlag('_discount_pending', false);
        setText('_discount_pending_side', '');
      }
    }
    const text = next.final_amount_cents.text;
    if (text.trim() === '') {
      clearDerivedWhenFinalCleared();
    } else {
      const final = parseBillCents(text);
      if (final === null) {
        clear('unit_price_cents');
        clear('discount_rate');
        setFlag('_final_entered', true);
      } else {
        applyFromFinal(final, false);
      }
    }
    syncPricingMode();
    return next;
  }

  if (changed === 'unit_price_cents') {
    const text = next.unit_price_cents.text;
    if (!shouldReverseQty('unit_price_cents')) {
      markLastPrice('final');
      if (flag('_discount_pending')) {
        const side = next._discount_pending_side?.text ?? '';
        if (side === '') setText('_discount_pending_side', 'final');
        else if (side === 'original') {
          setFlag('_discount_pending', false);
          setText('_discount_pending_side', '');
        }
      }
    }
    if (shouldReverseQty('unit_price_cents')) {
      setText('_reverse_qty_field', 'unit_price_cents');
      const final = parseBillCents(next.final_amount_cents.text);
      if (text.trim() === '') {
        clear('quantity');
        clear('original_unit_price_cents');
        setFlag('_quantity_derived', true);
      } else {
        const unit = parseBillCents(text);
        const qty =
          final !== null && final > 0n && unit !== null && unit > 0n ? exactQty(final, unit) : null;
        if (qty === null) {
          clear('quantity');
          clear('original_unit_price_cents');
          setFlag('_quantity_derived', true);
          if (final !== null && final > 0n) setError('quantity_not_divisible');
        } else {
          setText('quantity', String(qty));
          setFlag('_quantity_derived', true);
          setText('original_unit_price_cents', exactUnitText(effectiveOriginal(), qty));
        }
      }
      syncPricingMode();
      return next;
    }
    setText('_paid_basis', 'unit');
    setFlag('_quantity_derived', false);
    setText('_reverse_qty_field', '');
    if (text.trim() === '') {
      clearDerivedWhenFinalCleared();
    } else {
      const unit = parseBillCents(text);
      const qty = parseBillQuantity(next.quantity.text);
      if (unit === null) {
        clear('final_amount_cents');
        clear('discount_rate');
        setFlag('_final_entered', true);
        setError('amount_out_of_range');
      } else if (qty === null) {
        setFlag('_final_entered', true);
      } else {
        const final = unit * qty;
        if (final > MAX_INT64) {
          clear('final_amount_cents');
          clear('discount_rate');
          setFlag('_final_entered', true);
          setError('amount_overflow');
        } else {
          set('final_amount_cents', final);
          applyFromFinal(final, true);
        }
      }
    }
    syncPricingMode();
    return next;
  }

  if (changed === 'discount_amount_cents') {
    settleQuantityDerived();
    const text = next.discount_amount_cents.text;
    const qty = parseBillQuantity(next.quantity.text);
    if (text.trim() === '') {
      // 优惠清空视为 0：保留最近输入的一侧价格，另一侧同步为同值。
      setFlag('_discount_entered', false);
      setFlag('_discount_pending', false);
      setText('_discount_pending_side', '');
      clear('discount_rate');
      const original = originalCents();
      const final = finalCents();
      if (original !== null && final !== null) {
        if (lastPrice() === 'final') {
          set('original_amount_cents', final);
          setText('original_unit_price_cents', exactUnitText(final, qty));
          setFlag('_original_entered', false);
          setText('_original_basis', 'total');
        } else {
          set('final_amount_cents', original);
          setText('unit_price_cents', exactUnitText(original, qty));
          setFlag('_final_entered', false);
          setText('_paid_basis', 'total');
        }
      } else if (original !== null) {
        set('final_amount_cents', original);
        setText('unit_price_cents', exactUnitText(original, qty));
        setFlag('_final_entered', false);
        setText('_paid_basis', 'total');
      } else if (final !== null) {
        set('original_amount_cents', final);
        setText('original_unit_price_cents', exactUnitText(final, qty));
        setFlag('_original_entered', false);
        setText('_original_basis', 'total');
      }
      syncPricingMode();
      return next;
    }
    setFlag('_discount_entered', true);
    if (!hasOriginalText() && !hasFinalText()) {
      setFlag('_discount_pending', true);
      setText('_discount_pending_side', '');
    } else {
      setFlag('_discount_pending', false);
      setText('_discount_pending_side', '');
    }
    const discount = parseBillCents(text);
    if (discount === null) {
      syncPricingMode();
      return next;
    }
    const original = originalCents();
    const final = finalCents();
    // 优惠优先级最低：保留最近输入的一侧价格，重算更久未输入的另一侧。
    const anchorOriginal = lastPrice() === 'final' && final !== null ? false : original !== null;
    if (anchorOriginal && original !== null) {
      if (discount <= original) {
        const nextFinal = original - discount;
        set('final_amount_cents', nextFinal);
        setText('unit_price_cents', exactUnitText(nextFinal, qty));
        setText('discount_rate', discountRateInput(original, nextFinal));
        setFlag('_final_entered', false);
        setText('_paid_basis', 'total');
      } else {
        clear('discount_rate');
        setError('amount_out_of_range');
      }
    } else if (final !== null) {
      const nextOriginal = final + discount;
      if (nextOriginal > MAX_INT64) {
        setError('amount_overflow');
      } else if (nextOriginal <= 0n) {
        clear('original_amount_cents');
        clear('original_unit_price_cents');
        clear('discount_rate');
        setFlag('_original_entered', false);
        setText('_original_basis', 'total');
      } else {
        set('original_amount_cents', nextOriginal);
        setText('original_unit_price_cents', exactUnitText(nextOriginal, qty));
        setText('discount_rate', discountRateInput(nextOriginal, final));
        setFlag('_original_entered', false);
        setText('_original_basis', 'total');
      }
    }
    syncPricingMode();
    return next;
  }

  if (changed === 'discount_rate') {
    settleQuantityDerived();
    const text = next.discount_rate.text;
    if (text.trim() === '') {
      setError(billPricingError(draft));
      return next;
    }
    const rate = discountRateFraction(text);
    if (!rate) {
      setError(billPricingError(draft));
      return next;
    }
    const qty = parseBillQuantity(next.quantity.text);
    if (
      flag('_original_entered') ||
      (!flag('_final_entered') && next.original_amount_cents.text.trim() !== '')
    ) {
      const original = parseBillCents(next.original_amount_cents.text);
      if (original === null || original <= 0n) return next;
      const final = (original * rate.numerator) / rate.denominator;
      const discount = original - final;
      set('final_amount_cents', final);
      setText(
        'discount_amount_cents',
        discount > 0n ? decimalAmount(new LosslessNumber(String(discount))) : '',
      );
      setText('unit_price_cents', exactUnitText(final, qty));
      setFlag('_discount_entered', discount > 0n);
      setFlag('_final_entered', false);
      setText('_paid_basis', 'total');
    } else if (flag('_final_entered')) {
      const final = parseBillCents(next.final_amount_cents.text);
      if (final === null || final <= 0n) return next;
      if (rate.numerator === 0n) {
        setError('amount_out_of_range');
        return next;
      }
      const original = (final * rate.denominator + rate.numerator / 2n) / rate.numerator;
      if (original > MAX_INT64 || original < final) {
        setError('amount_overflow');
        return next;
      }
      const discount = original - final;
      set('original_amount_cents', original);
      setText('original_unit_price_cents', exactUnitText(original, qty));
      setText(
        'discount_amount_cents',
        discount > 0n ? decimalAmount(new LosslessNumber(String(discount))) : '',
      );
      setFlag('_original_entered', false);
      setFlag('_discount_entered', false);
      setText('_original_basis', 'total');
    }
    syncPricingMode();
    return next;
  }

  if (changed === 'quantity') {
    if (next.quantity.text.trim() === '') {
      setFlag('_quantity_derived', true);
      setText('_reverse_qty_field', '');
      syncPricingMode();
      return next;
    }
    const qty = parseBillQuantity(next.quantity.text);
    if (qty === null) {
      setFlag('_quantity_derived', false);
      setText('_reverse_qty_field', '');
      syncPricingMode();
      return next;
    }
    setFlag('_quantity_derived', false);
    setText('_reverse_qty_field', '');
    let originalScaled = false;
    if (
      next._original_basis?.text === 'unit' &&
      next.original_unit_price_cents.text.trim() !== ''
    ) {
      const origUnit = parseBillCents(next.original_unit_price_cents.text);
      if (origUnit === null) {
        clear('original_amount_cents');
        clear('discount_rate');
        setError('amount_out_of_range');
        syncPricingMode();
        return next;
      }
      const original = origUnit * qty;
      if (original > MAX_INT64) {
        clear('original_amount_cents');
        clear('discount_rate');
        setError('amount_overflow');
        syncPricingMode();
        return next;
      }
      set('original_amount_cents', original);
      setFlag('_original_entered', true);
      originalScaled = true;
    }
    if (next._paid_basis?.text === 'unit' && next.unit_price_cents.text.trim() !== '') {
      const unit = parseBillCents(next.unit_price_cents.text);
      if (unit === null) {
        clear('final_amount_cents');
        clear('discount_rate');
        setError('amount_out_of_range');
        syncPricingMode();
        return next;
      }
      const final = unit * qty;
      if (final > MAX_INT64) {
        clear('final_amount_cents');
        clear('discount_rate');
        setError('amount_overflow');
        syncPricingMode();
        return next;
      }
      set('final_amount_cents', final);
      setFlag('_final_entered', true);
      if (flag('_original_entered')) {
        const original = parseBillCents(next.original_amount_cents.text);
        if (!originalScaled) setText('original_unit_price_cents', exactUnitText(original, qty));
        if (original !== null && original > 0n && final <= original) {
          const discount = original - final;
          setText(
            'discount_amount_cents',
            discount > 0n ? decimalAmount(new LosslessNumber(String(discount))) : '',
          );
          setText('discount_rate', discountRateInput(original, final));
          setFlag('_discount_entered', false);
        } else {
          clear('discount_amount_cents');
          clear('discount_rate');
          if (original !== null) setError('amount_out_of_range');
        }
      } else if (flag('_discount_entered')) {
        const discount = parseDiscount();
        if (discount !== null) {
          const original = final + discount;
          if (original > MAX_INT64) setError('amount_overflow');
          else if (original > 0n) {
            set('original_amount_cents', original);
            setText('original_unit_price_cents', exactUnitText(original, qty));
            setText('discount_rate', discountRateInput(original, final));
            setFlag('_original_entered', false);
            setText('_original_basis', 'total');
          }
        }
      } else {
        const rate =
          next.discount_rate.text.trim() !== ''
            ? discountRateFraction(next.discount_rate.text)
            : null;
        if (rate && rate.numerator > 0n && final > 0n) {
          const derivedOriginal = (final * rate.denominator + rate.numerator / 2n) / rate.numerator;
          if (derivedOriginal > MAX_INT64 || derivedOriginal < final) {
            setError('amount_overflow');
          } else {
            const discount = derivedOriginal - final;
            set('original_amount_cents', derivedOriginal);
            setText('original_unit_price_cents', exactUnitText(derivedOriginal, qty));
            setText(
              'discount_amount_cents',
              discount > 0n ? decimalAmount(new LosslessNumber(String(discount))) : '',
            );
            setFlag('_original_entered', false);
            setText('_original_basis', 'total');
          }
        } else {
          clear('original_amount_cents');
          clear('original_unit_price_cents');
          clear('discount_amount_cents');
          clear('discount_rate');
          setFlag('_original_entered', false);
          setText('_original_basis', 'total');
        }
      }
      syncPricingMode();
      return next;
    }
    if (originalScaled) {
      const original = parseBillCents(next.original_amount_cents.text);
      if (original !== null && original > 0n) {
        if (flag('_discount_entered')) {
          const discount = parseDiscount();
          if (discount !== null && discount <= original) {
            const final = original - discount;
            set('final_amount_cents', final);
            setText('unit_price_cents', exactUnitText(final, qty));
            setText('discount_rate', discountRateInput(original, final));
            setFlag('_final_entered', false);
            setText('_paid_basis', 'total');
          } else {
            clear('discount_rate');
            if (discount !== null) setError('amount_out_of_range');
          }
        } else if (flag('_final_entered')) {
          const final = parseBillCents(next.final_amount_cents.text);
          setText('unit_price_cents', exactUnitText(final, qty));
          if (final !== null && final <= original) {
            const discount = original - final;
            setText(
              'discount_amount_cents',
              discount > 0n ? decimalAmount(new LosslessNumber(String(discount))) : '',
            );
            setText('discount_rate', discountRateInput(original, final));
            setFlag('_discount_entered', false);
          } else {
            clear('discount_amount_cents');
            clear('discount_rate');
            if (final !== null) setError('amount_out_of_range');
          }
        } else {
          // 未填实付时保留空占位，不再按原价自动补齐实付。
          clear('discount_amount_cents');
          clear('discount_rate');
          clear('unit_price_cents');
          setFlag('_final_entered', false);
          setFlag('_discount_entered', false);
          setText('_paid_basis', 'total');
        }
      }
      syncPricingMode();
      return next;
    }
    setText('original_unit_price_cents', exactUnitText(effectiveOriginal(), qty));
    setText('unit_price_cents', exactUnitText(parseBillCents(next.final_amount_cents.text), qty));
    syncPricingMode();
    return next;
  }

  return next;
}
export function newSnapshot(table: string, id: string, now: number): Record<string, unknown> {
  const snapshot: Record<string, unknown> = { id, created_at: now, updated_at: now };
  for (const field of editorFields(table)) {
    if (field.default !== undefined) snapshot[field.name] = field.default;
    else if (field.required)
      snapshot[field.name] = field.format === 'ts_ms' ? now : field.type === 'int' ? 0 : '';
  }
  if (table === 'bills')
    Object.assign(snapshot, {
      transaction_type: 'expense',
      category: 'other',
      payment_method: 'other',
    });
  if (table === 'diary_entries') Object.assign(snapshot, { mood: 'neutral', tags_json: '[]' });
  return snapshot;
}
export function draftChanged(draft: Draft, initial: Draft): boolean {
  return Object.keys(draft).some(
    (key) =>
      !key.startsWith('_') &&
      (draft[key].text !== initial[key]?.text || draft[key].mode !== initial[key]?.mode),
  );
}
export class FieldError extends Error {
  constructor(
    public field: string,
    public reason: string,
  ) {
    super(reason);
  }
}
function inputValue(field: EditorField, text: string): unknown {
  if (field.format === 'amount_cents') return amountCents(text.trim());
  if (field.format === 'ts_ms') {
    const number = new Date(text).getTime();
    if (!Number.isSafeInteger(number) || number <= 0) throw new Error('date');
    return number;
  }
  if (field.type === 'int') {
    if (
      !/^-?\d+$/.test(text) ||
      BigInt(text) < -9223372036854775808n ||
      BigInt(text) > 9223372036854775807n
    )
      throw new Error('number');
    return new LosslessNumber(text);
  }
  if (field.type === 'real') {
    if (!/^-?(\d+\.?\d*|\.\d+)(e[+-]?\d+)?$/i.test(text) || !Number.isFinite(Number(text)))
      throw new Error('number');
    return new LosslessNumber(text);
  }
  if (field.format === 'json') {
    const value = parseExactJSON(text);
    if (
      field.name === 'tags_json' &&
      (!Array.isArray(value) ||
        !value.every(
          (tag) =>
            tag &&
            typeof tag === 'object' &&
            typeof tag.key === 'string' &&
            typeof tag.value === 'string',
        ))
    )
      throw new Error('tags');
  }
  return text;
}
export function editedSnapshot(
  table: string,
  original: Record<string, unknown>,
  draft: Draft,
  initial: Draft,
  creating = false,
): Record<string, unknown> {
  const snapshot = { ...original };
  if (table === 'bills') {
    if (!Object.hasOwn(snapshot, 'quantity')) snapshot.quantity = 1;
    if (!Object.hasOwn(snapshot, 'pricing_mode')) snapshot.pricing_mode = 'totalDiscount';
    if (billRateInvalid(draft)) throw new FieldError('discount_rate', 'rate');
    const pricingError = billPricingError(draft);
    if (pricingError === 'quantity_not_divisible')
      throw new FieldError('quantity', 'quantity_not_divisible');
    if (pricingError === 'amount_out_of_range')
      throw new FieldError('final_amount_cents', 'amount_consistency');
    if (pricingError === 'amount_overflow')
      throw new FieldError('final_amount_cents', 'amount_overflow');
    for (const unitKey of ['original_unit_price_cents', 'unit_price_cents']) {
      const raw = draft[unitKey]?.text.trim() ?? '';
      if (raw !== '' && parseBillCents(raw) === null) throw new FieldError(unitKey, 'amount');
    }
  }
  const pricingKeys = [
    'quantity',
    'pricing_mode',
    'original_unit_price_cents',
    'unit_price_cents',
    'original_amount_cents',
    'discount_amount_cents',
    'final_amount_cents',
    'transaction_type',
    'discount_rate',
  ];
  const pricingChanged =
    table === 'bills' &&
    pricingKeys.some(
      (key) => draft[key]?.text !== initial[key]?.text || draft[key]?.mode !== initial[key]?.mode,
    );
  for (const field of editorFields(table)) {
    const value = draft[field.name];
    if (
      table === 'bills' &&
      ['original_unit_price_cents', 'unit_price_cents', 'pricing_mode'].includes(field.name)
    )
      continue;
    if (
      table === 'bills' &&
      field.name === 'discount_amount_cents' &&
      value.text.trim() === '' &&
      (creating || pricingChanged)
    ) {
      snapshot[field.name] = new LosslessNumber('0');
      continue;
    }
    if (
      table === 'bills' &&
      field.name === 'original_amount_cents' &&
      value.text.trim() === '' &&
      (creating || pricingChanged)
    ) {
      // 单步填实付或非支出账单时，原价合计默认等于实付合计。
      if (
        (draft.transaction_type.text !== 'expense' ||
          draft.discount_amount_cents.text.trim() === '') &&
        draft.final_amount_cents.text.trim() !== ''
      ) {
        try {
          snapshot[field.name] = inputValue(field, draft.final_amount_cents.text);
        } catch (error) {
          throw new FieldError(field.name, error instanceof Error ? error.message : 'invalid');
        }
        continue;
      }
    }
    if (
      table === 'bills' &&
      field.name === 'final_amount_cents' &&
      value.text.trim() === '' &&
      (creating || pricingChanged) &&
      draft.transaction_type.text === 'expense' &&
      draft.discount_amount_cents.text.trim() === '' &&
      draft.original_amount_cents.text.trim() !== ''
    ) {
      // 单步填原价时，实付合计默认等于原价合计。
      try {
        snapshot[field.name] = inputValue(field, draft.original_amount_cents.text);
      } catch (error) {
        throw new FieldError(field.name, error instanceof Error ? error.message : 'invalid');
      }
      continue;
    }
    if (
      !(
        pricingChanged &&
        [
          'quantity',
          'original_amount_cents',
          'discount_amount_cents',
          'final_amount_cents',
        ].includes(field.name)
      ) &&
      value.mode === initial[field.name].mode &&
      value.text === initial[field.name].text
    )
      continue;
    if (value.mode === 'missing') continue;
    if (value.mode === 'null') {
      if (field.nullable) snapshot[field.name] = null;
      else throw new FieldError(field.name, 'required');
      continue;
    }
    try {
      snapshot[field.name] = inputValue(field, value.text);
    } catch (error) {
      throw new FieldError(field.name, error instanceof Error ? error.message : 'invalid');
    }
  }
  if (table === 'bills') {
    const quantity = integer(snapshot.quantity);
    if (quantity === null || quantity <= 0n) throw new FieldError('quantity', 'number');
    if (creating || pricingChanged) {
      const expense = snapshot.transaction_type === 'expense';
      const origTotal = integer(snapshot.original_amount_cents);
      const finalTotal = integer(snapshot.final_amount_cents);
      const exactOrNull = (total: bigint | null) =>
        total !== null && total >= 0n && total % quantity === 0n
          ? new LosslessNumber(String(total / quantity))
          : null;
      if (!expense) {
        if (finalTotal !== null)
          snapshot.original_amount_cents = new LosslessNumber(String(finalTotal));
        snapshot.discount_amount_cents = new LosslessNumber('0');
        snapshot.pricing_mode = 'totalDiscount';
        snapshot.original_unit_price_cents = exactOrNull(finalTotal);
        snapshot.unit_price_cents = null;
      } else {
        snapshot.original_unit_price_cents = exactOrNull(origTotal);
        const exactFinalUnit = exactOrNull(finalTotal);
        const unitMode =
          quantity > 1n && draft._paid_basis?.text === 'unit' && exactFinalUnit !== null;
        snapshot.pricing_mode = unitMode ? 'unitPrice' : 'totalDiscount';
        snapshot.unit_price_cents = unitMode ? exactFinalUnit : null;
      }
    }
  }
  for (const field of editorFields(table)) {
    if (
      field.required &&
      (snapshot[field.name] == null ||
        (['title', 'name'].includes(field.name) && !String(snapshot[field.name]).trim()))
    )
      throw new FieldError(field.name, 'required');
  }
  if (
    table === 'bills' &&
    snapshot.transaction_type === 'storedValueUse' &&
    !snapshot.stored_value_account_id
  )
    throw new FieldError('stored_value_account_id', 'required');
  if (table === 'bills' && (creating || pricingChanged)) {
    const original = integer(snapshot.original_amount_cents),
      discount = integer(snapshot.discount_amount_cents),
      final = integer(snapshot.final_amount_cents);
    if (
      original === null ||
      discount === null ||
      final === null ||
      original <= 0n ||
      discount < 0n ||
      final < 0n ||
      original - discount !== final ||
      (snapshot.transaction_type !== 'expense' && (discount !== 0n || final <= 0n))
    )
      throw new FieldError('final_amount_cents', 'amount_consistency');
  }
  return snapshot;
}
export function freezeWrite(
  table: string,
  id: string,
  generation: string,
  row: Row | undefined,
  snapshot: Record<string, unknown>,
  method: WriteMethod,
  now = Date.now(),
  mutationId: string = crypto.randomUUID(),
): FrozenWrite {
  const payload: RecordMutation | RecordDeletion = {
    mutationId,
    generation,
    baseVersion: row?.version ?? 0,
    dataVersion: entity(table)?.dataVersion ?? 1,
    updatedAtMs: now,
  };
  if (method !== 'DELETE') (payload as RecordMutation).snapshot = snapshot;
  return Object.freeze({ table, id, method, body: serializeCloudJSON(payload) });
}
export function resolveWrite(
  write: FrozenWrite,
  resolution: 'local' | 'remote',
  version: unknown,
  mutationId: string = crypto.randomUUID(),
): FrozenWrite {
  const payload = parseCloudJSON(write.body) as Record<string, unknown>;
  // 原请求已经得到冲突回执；人工确认是一项新操作，基础版本与候选内容保持不变。
  return Object.freeze({
    ...write,
    body: serializeCloudJSON({ ...payload, mutationId, resolution, expectedVersion: version }),
  });
}
export function changedFields(
  table: string,
  ...snapshots: (Record<string, unknown> | undefined | null)[]
): string[] {
  const keys = new Set(snapshots.flatMap((snapshot) => Object.keys(snapshot ?? {})));
  const system = new Set([
    '_media',
    ...((entity(table)?.fields as readonly (EditorField & { system?: boolean })[]) ?? [])
      .filter((field) => field.system)
      .map((field) => field.name),
  ]);
  return [...keys].filter(
    (key) =>
      !system.has(key) &&
      new Set(
        snapshots.map((snapshot) =>
          Object.hasOwn(snapshot ?? {}, key) ? stringify(snapshot?.[key]) : undefined,
        ),
      ).size > 1,
  );
}
