import Foundation

/// 单价/总价轴的当前主输入来源：决定修改数量时是按单价缩放还是固定总价刷新单价。
nonisolated enum PricingSideBasis: Equatable {
    case total
    case unit
}

nonisolated enum PriceSide: Equatable {
    case original
    case final
}

/// 金额输入错误分类；存在错误时禁止保存，但不清空用户已填写的其他字段。
nonisolated enum BillPricingError: Equatable {
    case quantityNotDivisible
    case amountOutOfRange
    case amountOverflow
}

/// 账单金额与数量的基础精确整数分运算。
nonisolated enum BillPricing {
    static func discountRateFraction(_ text: String) -> Decimal? {
        let text = text.replacingOccurrences(of: "折", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(text.count),
              text.range(of: #"^(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$"#, options: .regularExpression) != nil else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let whole = parts[0].drop(while: { $0 == "0" })
        // 先按原文限制上界，避免高精度小数被 Decimal 舍入为 10 后误通过。
        guard whole.count < 2 || (whole == "10" && (parts.count == 1 || parts[1].allSatisfy { $0 == "0" })),
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return value / 10
    }

    static func quantity(_ text: String) -> Int64? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int64(text), value > 0 else { return nil }
        return value
    }

    static func total(unit: Int64, quantity: Int64) -> Int64? {
        guard unit >= 0, quantity > 0 else { return nil }
        let result = unit.multipliedReportingOverflow(by: quantity)
        return result.overflow ? nil : result.partialValue
    }

    static func sum(_ a: Int64, _ b: Int64) -> Int64? {
        guard a >= 0, b >= 0 else { return nil }
        let result = a.addingReportingOverflow(b)
        return result.overflow ? nil : result.partialValue
    }

    static func amounts(originalUnit: Int64, quantity: Int64, mode: BillPricingMode,
                        discount: Int64 = 0, unit: Int64? = nil) -> (original: Int64, discount: Int64, final: Int64)? {
        guard let original = total(unit: originalUnit, quantity: quantity), original > 0 else { return nil }
        let final: Int64
        switch mode {
        case .totalDiscount:
            guard (0...original).contains(discount) else { return nil }
            final = original - discount
        case .unitPrice:
            guard let unit, let subtotal = total(unit: unit, quantity: quantity) else { return nil }
            final = subtotal
        }
        guard (0...original).contains(final) else { return nil }
        return (original, original - final, final)
    }

    static func exactUnit(total: Int64, quantity: Int64) -> Int64? {
        guard total >= 0, quantity > 0, total % quantity == 0 else { return nil }
        return total / quantity
    }

    /// 不能整除时提供四舍五入的约算单价仅作参考展示，不写入持久化单价字段。
    static func approxUnit(total: Int64, quantity: Int64) -> Int64? {
        guard total >= 0, quantity > 0, total % quantity != 0 else { return nil }
        var value = Decimal(total) / Decimal(quantity)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    static func exactQuantity(total: Int64, unit: Int64) -> Int64? {
        guard total > 0, unit > 0, total % unit == 0 else { return nil }
        return total / unit
    }

    static func formatCents(_ cents: Int64) -> String {
        let negative = cents < 0
        let absValue = cents == .min ? UInt64(Int64.max) + 1 : UInt64(abs(cents))
        let whole = absValue / 100
        let fraction = absValue % 100
        let fractionText = fraction < 10 ? "0\(fraction)" : "\(fraction)"
        return "\(negative ? "-" : "")\(whole).\(fractionText)"
    }

    static func parseCents(_ text: String) -> Int64? {
        let sanitized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "¥", with: "")
        guard (1...80).contains(sanitized.count),
              sanitized.range(of: #"^(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$"#, options: .regularExpression) != nil,
              let amount = Decimal(string: sanitized, locale: Locale(identifier: "en_US_POSIX")),
              amount >= 0 else { return nil }
        var source = amount * Decimal(100)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &source, 0, .plain)
        let maxDecimal = Decimal(Int64.max)
        guard rounded <= maxDecimal else { return nil }
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    static func rateInput(original: Int64, final: Int64) -> String {
        guard original > 0, final >= 0, final < original else { return "" }
        let rate = truncatedDecimal(Decimal(final) / Decimal(original) * Decimal(10), scale: 2)
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSDecimalNumber(decimal: rate)) ?? "\(rate)"
    }

    static func finalCents(original: Int64, rateFraction: Decimal) -> Int64? {
        guard original > 0, rateFraction >= 0, rateFraction <= 1 else { return nil }
        let cents = truncatedDecimal(Decimal(original) * rateFraction, scale: 0)
        return NSDecimalNumber(decimal: cents).int64Value
    }

    static func originalFromFinal(final: Int64, rateFraction: Decimal) -> Int64? {
        guard final > 0, rateFraction > 0, rateFraction <= 1 else { return nil }
        var source = Decimal(final) / rateFraction
        var rounded = Decimal()
        NSDecimalRound(&rounded, &source, 0, .plain)
        let maxDecimal = Decimal(Int64.max)
        guard rounded <= maxDecimal else { return nil }
        let value = NSDecimalNumber(decimal: rounded).int64Value
        return value >= final ? value : nil
    }

    private static func truncatedDecimal(_ value: Decimal, scale: Int) -> Decimal {
        var source = value
        var result = Decimal()
        NSDecimalRound(&result, &source, scale, .down)
        return result
    }
}

/// 记一笔统一金额草稿：以「原价合计 − 优惠 = 实付合计」为唯一真相，单价按数量自然展开并支持双向联动。
nonisolated struct BillPricingDraft: Equatable {
    struct Source: Equatable {
        let quantity: Int64
        let billType: BillType
        let pricingMode: BillPricingMode
        let originalTotalText: String
        let originalUnitText: String
        let finalTotalText: String
        let unitPriceText: String
        let discountText: String
        let rateText: String
        let originalUnitPriceCents: Int64?
        let unitPriceCents: Int64?
        let originalAmountCents: Int64
        let discountAmountCents: Int64
        let finalAmountCents: Int64
    }

    enum ReverseUnitField: Equatable {
        case originalUnit
        case unitPrice
    }

    var billType: BillType
    var quantityText: String
    var originalTotalText: String
    var originalUnitText: String
    var finalTotalText: String
    var unitPriceText: String
    var discountText: String
    var rateText: String
    var originalEntered = false
    var discountEntered = false
    var finalEntered = false
    var originalSideBasis: PricingSideBasis = .total
    var paidSideBasis: PricingSideBasis = .total
    var quantityDerived = false
    var reverseQuantityField: ReverseUnitField? = nil
    var error: BillPricingError? = nil
    var lastPrice: PriceSide? = nil
    var discountPending = false
    var discountPendingSide: PriceSide? = nil
    let source: Source?
    private var isDuplicate: Bool

    init(
        billType: BillType = .expense,
        quantityText: String = "1",
        originalTotalText: String = "",
        originalUnitText: String = "",
        finalTotalText: String = "",
        unitPriceText: String = "",
        discountText: String = "",
        rateText: String = "",
        originalEntered: Bool = false,
        discountEntered: Bool = false,
        finalEntered: Bool = false,
        originalSideBasis: PricingSideBasis = .total,
        paidSideBasis: PricingSideBasis = .total,
        quantityDerived: Bool = false,
        error: BillPricingError? = nil,
        lastPrice: PriceSide? = nil,
        discountPending: Bool = false,
        discountPendingSide: PriceSide? = nil,
        source: Source? = nil,
        isDuplicate: Bool = false
    ) {
        self.billType = billType
        self.quantityText = quantityText
        self.originalTotalText = originalTotalText
        self.originalUnitText = originalUnitText
        self.finalTotalText = finalTotalText
        self.unitPriceText = unitPriceText
        self.discountText = discountText
        self.rateText = rateText
        self.originalEntered = originalEntered
        self.discountEntered = discountEntered
        self.finalEntered = finalEntered
        self.originalSideBasis = originalSideBasis
        self.paidSideBasis = paidSideBasis
        self.quantityDerived = quantityDerived
        self.error = error
        self.lastPrice = lastPrice
        self.discountPending = discountPending
        self.discountPendingSide = discountPendingSide
        self.source = source
        self.isDuplicate = isDuplicate
    }

    init(bill: BillRecord?, isDuplicate: Bool = false) {
        guard let bill else {
            self.init()
            return
        }
        let type = bill.billType
        let qty = max(1, bill.quantity)
        let mode = BillPricingMode(rawValue: bill.pricingMode) ?? .totalDiscount
        if type != .expense {
            let exactUnit = (bill.originalUnitPriceCents ?? bill.unitPriceCents)
                .flatMap { BillPricing.total(unit: $0, quantity: qty) == bill.finalAmountCents ? $0 : nil }
                ?? BillPricing.exactUnit(total: bill.finalAmountCents, quantity: qty)
            let finalText = BillPricing.formatCents(bill.finalAmountCents)
            let unitText = exactUnit.map(BillPricing.formatCents) ?? ""
            let paidByUnit = qty > 1 && (bill.originalUnitPriceCents ?? bill.unitPriceCents)
                .map { BillPricing.total(unit: $0, quantity: qty) == bill.finalAmountCents } == true
            self.init(
                billType: type,
                quantityText: String(bill.quantity),
                finalTotalText: finalText,
                unitPriceText: unitText,
                finalEntered: true,
                paidSideBasis: paidByUnit ? .unit : .total,
                lastPrice: .original,
                source: Source(
                    quantity: bill.quantity,
                    billType: type,
                    pricingMode: mode,
                    originalTotalText: "",
                    originalUnitText: "",
                    finalTotalText: finalText,
                    unitPriceText: unitText,
                    discountText: "",
                    rateText: "",
                    originalUnitPriceCents: bill.originalUnitPriceCents,
                    unitPriceCents: bill.unitPriceCents,
                    originalAmountCents: bill.originalAmountCents,
                    discountAmountCents: bill.discountAmountCents,
                    finalAmountCents: bill.finalAmountCents
                ),
                isDuplicate: isDuplicate
            )
            return
        }
        // 不再对旧账单执行截断反除；不能整除时保留空白单价并由界面提示约算单价。
        let exactOrigUnit = bill.originalUnitPriceCents
            .flatMap { BillPricing.total(unit: $0, quantity: qty) == bill.originalAmountCents ? $0 : nil }
            ?? BillPricing.exactUnit(total: bill.originalAmountCents, quantity: qty)
        let exactFinalUnit = bill.unitPriceCents
            .flatMap { BillPricing.total(unit: $0, quantity: qty) == bill.finalAmountCents ? $0 : nil }
            ?? BillPricing.exactUnit(total: bill.finalAmountCents, quantity: qty)
        let origText = BillPricing.formatCents(bill.originalAmountCents)
        let origUnitText = exactOrigUnit.map(BillPricing.formatCents) ?? ""
        let finalText = BillPricing.formatCents(bill.finalAmountCents)
        let unitText = exactFinalUnit.map(BillPricing.formatCents) ?? ""
        let discText = bill.discountAmountCents > 0 ? BillPricing.formatCents(bill.discountAmountCents) : ""
        let rateStr = BillPricing.rateInput(original: bill.originalAmountCents, final: bill.finalAmountCents)
        let originalByUnit = qty > 1 && bill.originalUnitPriceCents != nil &&
            BillPricing.total(unit: bill.originalUnitPriceCents!, quantity: qty) == bill.originalAmountCents
        let paidByUnit = qty > 1 && mode == .unitPrice && bill.unitPriceCents != nil &&
            BillPricing.total(unit: bill.unitPriceCents!, quantity: qty) == bill.finalAmountCents
        self.init(
            billType: type,
            quantityText: String(bill.quantity),
            originalTotalText: origText,
            originalUnitText: origUnitText,
            finalTotalText: finalText,
            unitPriceText: unitText,
            discountText: discText,
            rateText: rateStr,
            originalEntered: true,
            discountEntered: bill.discountAmountCents > 0 && !paidByUnit,
            finalEntered: paidByUnit || bill.discountAmountCents == 0,
            originalSideBasis: originalByUnit ? .unit : .total,
            paidSideBasis: paidByUnit ? .unit : .total,
            lastPrice: .original,
            source: Source(
                quantity: bill.quantity,
                billType: type,
                pricingMode: mode,
                originalTotalText: origText,
                originalUnitText: origUnitText,
                finalTotalText: finalText,
                unitPriceText: unitText,
                discountText: discText,
                rateText: rateStr,
                originalUnitPriceCents: bill.originalUnitPriceCents,
                unitPriceCents: bill.unitPriceCents,
                originalAmountCents: bill.originalAmountCents,
                discountAmountCents: bill.discountAmountCents,
                finalAmountCents: bill.finalAmountCents
            ),
            isDuplicate: isDuplicate
        )
    }

    var quantity: Int64? { BillPricing.quantity(quantityText) }
    var isMultiple: Bool { (quantity ?? 1) > 1 }
    var showUnitFields: Bool { (quantity ?? 0) > 1 || quantityText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || quantityDerived }
    var isRateInvalid: Bool {
        billType == .expense && !rateText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && BillPricing.discountRateFraction(rateText) == nil
    }

    private func trimmedEmpty(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func discountCents(_ text: String? = nil) -> Int64? {
        let raw = (text ?? discountText).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? 0 : BillPricing.parseCents(raw)
    }

    var effectiveOriginalTotalCents: Int64? {
        if billType != .expense {
            return BillPricing.parseCents(finalTotalText).flatMap { $0 > 0 ? $0 : nil }
        }
        if !trimmedEmpty(originalTotalText) {
            return BillPricing.parseCents(originalTotalText).flatMap { $0 > 0 ? $0 : nil }
        }
        if trimmedEmpty(discountText), !trimmedEmpty(finalTotalText) {
            return BillPricing.parseCents(finalTotalText).flatMap { $0 > 0 ? $0 : nil }
        }
        return nil
    }

    var implicitOriginalPlaceholderCents: Int64? {
        guard billType == .expense, trimmedEmpty(originalTotalText), trimmedEmpty(discountText), !trimmedEmpty(finalTotalText) else { return nil }
        return BillPricing.parseCents(finalTotalText).flatMap { $0 > 0 ? $0 : nil }
    }

    var implicitFinalPlaceholderCents: Int64? {
        guard billType == .expense, trimmedEmpty(finalTotalText), trimmedEmpty(discountText), !trimmedEmpty(originalTotalText) else { return nil }
        return BillPricing.parseCents(originalTotalText).flatMap { $0 > 0 ? $0 : nil }
    }

    var approxOriginalUnitCents: Int64? {
        guard billType == .expense, let qty = quantity, qty > 1, trimmedEmpty(originalUnitText),
              let total = effectiveOriginalTotalCents else { return nil }
        return BillPricing.approxUnit(total: total, quantity: qty)
    }

    var approxUnitPriceCents: Int64? {
        guard let qty = quantity, qty > 1, trimmedEmpty(unitPriceText),
              let total = BillPricing.parseCents(finalTotalText) else { return nil }
        return BillPricing.approxUnit(total: total, quantity: qty)
    }

    var keepsSourcePricing: Bool {
        guard let source, error == nil, !isRateInvalid else { return false }
        return quantity == source.quantity &&
            billType == source.billType &&
            originalTotalText == source.originalTotalText &&
            originalUnitText == source.originalUnitText &&
            finalTotalText == source.finalTotalText &&
            unitPriceText == source.unitPriceText &&
            discountText == source.discountText &&
            rateText == source.rateText
    }

    var hasAnyAmountInput: Bool {
        !trimmedEmpty(originalTotalText) || !trimmedEmpty(originalUnitText) ||
            !trimmedEmpty(finalTotalText) || !trimmedEmpty(unitPriceText) || !trimmedEmpty(discountText)
    }

    var normalizedAmounts: (original: Int64, discount: Int64, final: Int64)? {
        if keepsSourcePricing, let source {
            return (source.originalAmountCents, source.discountAmountCents, source.finalAmountCents)
        }
        guard error == nil, !isRateInvalid, let qty = quantity else { return nil }
        if !trimmedEmpty(unitPriceText) {
            guard let u = BillPricing.parseCents(unitPriceText),
                  BillPricing.total(unit: u, quantity: qty) != nil else { return nil }
        }
        if billType != .expense {
            guard let final = BillPricing.parseCents(finalTotalText), final > 0 else { return nil }
            return (final, 0, final)
        }
        if !trimmedEmpty(originalUnitText) {
            guard let u = BillPricing.parseCents(originalUnitText),
                  BillPricing.total(unit: u, quantity: qty) != nil else { return nil }
        }
        let final: Int64
        if trimmedEmpty(finalTotalText) && trimmedEmpty(discountText) && !trimmedEmpty(originalTotalText) {
            guard let parsed = BillPricing.parseCents(originalTotalText) else { return nil }
            final = parsed
        } else {
            guard let parsed = BillPricing.parseCents(finalTotalText) else { return nil }
            final = parsed
        }
        let original: Int64
        if trimmedEmpty(originalTotalText) && trimmedEmpty(discountText) {
            original = final
        } else {
            guard let parsed = BillPricing.parseCents(originalTotalText) else { return nil }
            original = parsed
        }
        guard original > 0, final >= 0, final <= original else { return nil }
        let discount: Int64
        if trimmedEmpty(discountText) {
            discount = original - final
        } else {
            guard let parsed = BillPricing.parseCents(discountText) else { return nil }
            discount = parsed
        }
        guard discount >= 0, discount == original - final else { return nil }
        return (original, discount, final)
    }

    var savedOriginalUnitPriceCents: Int64? {
        if keepsSourcePricing, let source { return source.originalUnitPriceCents }
        guard let qty = quantity, let amounts = normalizedAmounts else { return nil }
        let total = billType == .expense ? amounts.original : amounts.final
        return BillPricing.exactUnit(total: total, quantity: qty)
    }

    var savedUnitPriceCents: Int64? {
        if keepsSourcePricing, let source { return billType == .expense ? source.unitPriceCents : nil }
        guard billType == .expense, let qty = quantity, qty > 1, paidSideBasis == .unit,
              let amounts = normalizedAmounts else { return nil }
        return BillPricing.exactUnit(total: amounts.final, quantity: qty)
    }

    var savedPricingMode: BillPricingMode {
        if keepsSourcePricing, let source { return source.pricingMode }
        return (billType == .expense && (quantity ?? 1) > 1 && paidSideBasis == .unit && savedUnitPriceCents != nil)
            ? .unitPrice : .totalDiscount
    }

    private func exactUnitText(total: Int64?, qty: Int64?) -> String {
        guard let total, let qty, qty > 0, let unit = BillPricing.exactUnit(total: total, quantity: qty) else { return "" }
        return BillPricing.formatCents(unit)
    }

    private func applyFromOriginal(_ original: Int64, keepOriginalUnit: Bool) -> BillPricingDraft {
        var next = self
        let qty = next.quantity
        if !keepOriginalUnit { next.originalUnitText = next.exactUnitText(total: original, qty: qty) }
        next.originalEntered = true
        next.error = nil
        if isDuplicate {
            next.discountEntered = true
            if let discount = next.discountCents(), discount <= original {
                let final = original - discount
                next.finalTotalText = BillPricing.formatCents(final)
                next.unitPriceText = next.exactUnitText(total: final, qty: qty)
                next.rateText = BillPricing.rateInput(original: original, final: final)
                next.finalEntered = false
                next.paidSideBasis = .total
            } else {
                next.rateText = ""
                next.error = next.discountCents() != nil ? .amountOutOfRange : nil
            }
            return next
        }
        if next.finalEntered, !trimmedEmpty(next.finalTotalText) {
            next.applyDiscountFromFinal(original: original, qty: qty)
        } else if next.discountPending {
            next.applyPendingDiscountFromOriginal(original: original, qty: qty)
        } else if !trimmedEmpty(next.finalTotalText) {
            next.finalEntered = true
            next.applyDiscountFromFinal(original: original, qty: qty)
        } else {
            next.discountText = ""
            next.rateText = ""
            next.unitPriceText = ""
            next.finalEntered = false
            next.discountEntered = false
            next.paidSideBasis = .total
        }
        return next
    }

    private mutating func applyDiscountFromFinal(original: Int64, qty: Int64?) {
        if let final = BillPricing.parseCents(finalTotalText), final <= original {
            let discount = original - final
            discountText = discount > 0 ? BillPricing.formatCents(discount) : ""
            rateText = BillPricing.rateInput(original: original, final: final)
            discountEntered = false
        } else {
            discountText = ""
            rateText = ""
            discountEntered = false
            error = BillPricing.parseCents(finalTotalText) != nil ? .amountOutOfRange : nil
        }
    }

    private mutating func applyPendingDiscountFromOriginal(original: Int64, qty: Int64?) {
        if let discount = discountCents(), discount <= original {
            let final = original - discount
            finalTotalText = BillPricing.formatCents(final)
            unitPriceText = exactUnitText(total: final, qty: qty)
            rateText = BillPricing.rateInput(original: original, final: final)
            finalEntered = false
            paidSideBasis = .total
        } else {
            rateText = ""
            error = discountCents() != nil ? .amountOutOfRange : nil
        }
    }

    private func applyFromFinal(_ final: Int64, keepUnitPrice: Bool) -> BillPricingDraft {
        var next = self
        let qty = next.quantity
        if !keepUnitPrice { next.unitPriceText = next.exactUnitText(total: final, qty: qty) }
        next.finalEntered = true
        next.error = nil
        if isDuplicate {
            guard let discount = next.discountCents() else { return next }
            guard let original = BillPricing.sum(final, discount) else {
                next.error = .amountOverflow
                return next
            }
            next.discountEntered = true
            next.originalEntered = false
            if original <= 0 {
                next.originalTotalText = ""
                next.originalUnitText = ""
                next.rateText = ""
                next.originalSideBasis = .total
            } else {
                next.originalTotalText = BillPricing.formatCents(original)
                next.originalUnitText = next.exactUnitText(total: original, qty: qty)
                next.rateText = BillPricing.rateInput(original: original, final: final)
                next.originalSideBasis = .total
            }
            return next
        }
        if next.originalEntered, !trimmedEmpty(next.originalTotalText) {
            next.applyDiscountFromOriginal(final: final)
        } else if next.discountPending {
            next.applyPendingDiscountFromFinal(final: final, qty: qty)
        } else if !trimmedEmpty(next.originalTotalText) {
            next.originalEntered = true
            next.applyDiscountFromOriginal(final: final)
        } else {
            next.originalTotalText = ""
            next.originalUnitText = ""
            next.discountText = ""
            next.rateText = ""
            next.originalEntered = false
            next.discountEntered = false
            next.originalSideBasis = .total
        }
        return next
    }

    private mutating func applyDiscountFromOriginal(final: Int64) {
        if let original = BillPricing.parseCents(originalTotalText), original > 0, final <= original {
            let discount = original - final
            discountText = discount > 0 ? BillPricing.formatCents(discount) : ""
            rateText = BillPricing.rateInput(original: original, final: final)
            discountEntered = false
        } else {
            discountText = ""
            rateText = ""
            discountEntered = false
            error = BillPricing.parseCents(originalTotalText) != nil ? .amountOutOfRange : nil
        }
    }

    private mutating func applyPendingDiscountFromFinal(final: Int64, qty: Int64?) {
        guard let discount = discountCents() else { return }
        guard let original = BillPricing.sum(final, discount) else {
            error = .amountOverflow
            return
        }
        originalEntered = false
        originalSideBasis = .total
        if original <= 0 {
            originalTotalText = ""
            originalUnitText = ""
            rateText = ""
        } else {
            originalTotalText = BillPricing.formatCents(original)
            originalUnitText = exactUnitText(total: original, qty: qty)
            rateText = BillPricing.rateInput(original: original, final: final)
        }
    }

    private func shouldReverseQuantity(_ field: ReverseUnitField) -> Bool {
        trimmedEmpty(quantityText) || (quantityDerived && reverseQuantityField == field)
    }

    private mutating func settleQuantityDerived() {
        if !trimmedEmpty(quantityText) {
            quantityDerived = false
            reverseQuantityField = nil
        }
    }

    private mutating func keepDiscountForPriceEdit(original: Bool) {
        guard isDuplicate, billType == .expense else { return }
        // 复制草稿改价时，优惠金额固定，另一侧价格由当前输入推算。
        discountEntered = true
        if original { finalEntered = false }
        else { originalEntered = false }
    }

    // 清空原价或实付时保留另一侧价格并清空优惠；复制草稿的固定优惠随之失效，重新输入后按普通规则重算优惠。
    private mutating func clearDerivedWhenOriginalCleared() {
        originalTotalText = ""
        originalUnitText = ""
        discountText = ""
        rateText = ""
        originalEntered = false
        discountEntered = false
        discountPending = false
        discountPendingSide = nil
        isDuplicate = false
    }

    private mutating func clearDerivedWhenFinalCleared() {
        finalTotalText = ""
        unitPriceText = ""
        discountText = ""
        rateText = ""
        finalEntered = false
        discountEntered = false
        discountPending = false
        discountPendingSide = nil
        isDuplicate = false
    }

    func editingOriginalTotal(_ text: String) -> BillPricingDraft {
        var next = self
        next.originalTotalText = text
        next.originalSideBasis = .total
        next.settleQuantityDerived()
        next.error = nil
        next.lastPrice = .original
        if next.discountPending {
            switch next.discountPendingSide {
            case nil:
                next.discountPendingSide = .original
            case .final:
                next.discountPending = false
                next.discountPendingSide = nil
            default:
                break
            }
        }
        guard billType == .expense else { return next }
        if trimmedEmpty(text) {
            next.clearDerivedWhenOriginalCleared()
            return next
        }
        next.keepDiscountForPriceEdit(original: true)
        guard let original = BillPricing.parseCents(text), original > 0 else {
            next.originalUnitText = ""
            next.rateText = ""
            next.originalEntered = true
            return next
        }
        return next.applyFromOriginal(original, keepOriginalUnit: false)
    }

    func editingOriginalUnit(_ text: String) -> BillPricingDraft {
        var next = self
        let reverseQty = shouldReverseQuantity(.originalUnit)
        next.originalUnitText = text
        next.error = nil
        guard billType == .expense else { return next }
        if reverseQty {
            next.reverseQuantityField = .originalUnit
            let original = effectiveOriginalTotalCents
            if trimmedEmpty(text) {
                next.quantityText = ""
                next.unitPriceText = ""
                next.quantityDerived = true
                return next
            }
            let unit = BillPricing.parseCents(text).flatMap { $0 > 0 ? $0 : nil }
            guard let original, let unit, let qty = BillPricing.exactQuantity(total: original, unit: unit) else {
                next.quantityText = ""
                next.unitPriceText = ""
                next.quantityDerived = true
                next.error = original != nil ? .quantityNotDivisible : nil
                return next
            }
            next.quantityText = String(qty)
            next.quantityDerived = true
            next.unitPriceText = next.exactUnitText(total: BillPricing.parseCents(next.finalTotalText), qty: qty)
            return next
        }
        next.originalSideBasis = .unit
        next.quantityDerived = false
        next.reverseQuantityField = nil
        next.lastPrice = .original
        if next.discountPending {
            switch next.discountPendingSide {
            case nil:
                next.discountPendingSide = .original
            case .final:
                next.discountPending = false
                next.discountPendingSide = nil
            default:
                break
            }
        }
        if trimmedEmpty(text) {
            next.clearDerivedWhenOriginalCleared()
            return next
        }
        next.keepDiscountForPriceEdit(original: true)
        guard let unit = BillPricing.parseCents(text) else {
            next.originalTotalText = ""
            next.rateText = ""
            next.originalEntered = true
            next.error = .amountOutOfRange
            return next
        }
        guard let qty = next.quantity else {
            next.originalEntered = true
            return next
        }
        guard let original = BillPricing.total(unit: unit, quantity: qty) else {
            next.originalTotalText = ""
            next.rateText = ""
            next.originalEntered = true
            next.error = .amountOverflow
            return next
        }
        next.originalTotalText = BillPricing.formatCents(original)
        guard original > 0 else {
            next.rateText = ""
            next.originalEntered = true
            return next
        }
        return next.applyFromOriginal(original, keepOriginalUnit: true)
    }

    func editingFinalTotal(_ text: String) -> BillPricingDraft {
        var next = self
        next.finalTotalText = text
        next.paidSideBasis = .total
        next.settleQuantityDerived()
        next.error = nil
        next.lastPrice = .final
        if next.discountPending {
            switch next.discountPendingSide {
            case nil:
                next.discountPendingSide = .final
            case .original:
                next.discountPending = false
                next.discountPendingSide = nil
            default:
                break
            }
        }
        if billType != .expense {
            next.finalEntered = !trimmedEmpty(text)
            next.unitPriceText = next.exactUnitText(total: BillPricing.parseCents(text), qty: next.quantity)
            return next
        }
        if trimmedEmpty(text) {
            next.clearDerivedWhenFinalCleared()
            return next
        }
        next.keepDiscountForPriceEdit(original: false)
        guard let final = BillPricing.parseCents(text) else {
            next.unitPriceText = ""
            next.rateText = ""
            next.finalEntered = true
            return next
        }
        return next.applyFromFinal(final, keepUnitPrice: false)
    }

    func editingUnitPrice(_ text: String) -> BillPricingDraft {
        var next = self
        let reverseQty = shouldReverseQuantity(.unitPrice)
        next.unitPriceText = text
        next.error = nil
        if reverseQty {
            next.reverseQuantityField = .unitPrice
            let final = BillPricing.parseCents(finalTotalText).flatMap { $0 > 0 ? $0 : nil }
            if trimmedEmpty(text) {
                next.quantityText = ""
                if billType == .expense { next.originalUnitText = "" }
                next.quantityDerived = true
                return next
            }
            let unit = BillPricing.parseCents(text).flatMap { $0 > 0 ? $0 : nil }
            guard let final, let unit, let qty = BillPricing.exactQuantity(total: final, unit: unit) else {
                next.quantityText = ""
                if billType == .expense { next.originalUnitText = "" }
                next.quantityDerived = true
                next.error = final != nil ? .quantityNotDivisible : nil
                return next
            }
            next.quantityText = String(qty)
            next.quantityDerived = true
            if billType == .expense {
                next.originalUnitText = next.exactUnitText(total: effectiveOriginalTotalCents, qty: qty)
            }
            return next
        }
        next.paidSideBasis = .unit
        next.quantityDerived = false
        next.reverseQuantityField = nil
        next.lastPrice = .final
        if next.discountPending {
            switch next.discountPendingSide {
            case nil:
                next.discountPendingSide = .final
            case .original:
                next.discountPending = false
                next.discountPendingSide = nil
            default:
                break
            }
        }
        if trimmedEmpty(text) {
            if billType == .expense { next.clearDerivedWhenFinalCleared() }
            else { next.finalTotalText = ""; next.finalEntered = false }
            return next
        }
        next.keepDiscountForPriceEdit(original: false)
        guard let unit = BillPricing.parseCents(text) else {
            next.finalTotalText = ""
            next.rateText = ""
            next.finalEntered = true
            next.error = .amountOutOfRange
            return next
        }
        guard let qty = next.quantity else {
            next.finalEntered = true
            return next
        }
        guard let final = BillPricing.total(unit: unit, quantity: qty) else {
            next.finalTotalText = ""
            next.rateText = ""
            next.finalEntered = true
            next.error = .amountOverflow
            return next
        }
        next.finalTotalText = BillPricing.formatCents(final)
        if billType != .expense {
            next.finalEntered = true
            return next
        }
        return next.applyFromFinal(final, keepUnitPrice: true)
    }

    func editingDiscount(_ text: String) -> BillPricingDraft {
        var next = self
        next.discountText = text
        next.settleQuantityDerived()
        next.error = nil
        guard billType == .expense else { return next }
        let qty = next.quantity
        if trimmedEmpty(text) {
            // 优惠清空视为 0：保留最近输入的一侧，另一侧同步为同值。
            next.discountEntered = false
            next.discountPending = false
            next.discountPendingSide = nil
            next.rateText = ""
            let original = BillPricing.parseCents(next.originalTotalText).flatMap { $0 > 0 ? $0 : nil }
            let final = BillPricing.parseCents(next.finalTotalText)
            if let original, let final {
                if next.lastPrice == .final {
                    next.originalTotalText = BillPricing.formatCents(final)
                    next.originalUnitText = next.exactUnitText(total: final, qty: qty)
                    next.originalEntered = false
                    next.originalSideBasis = .total
                } else {
                    next.finalTotalText = BillPricing.formatCents(original)
                    next.unitPriceText = next.exactUnitText(total: original, qty: qty)
                    next.finalEntered = false
                    next.paidSideBasis = .total
                }
            } else if let original {
                next.finalTotalText = BillPricing.formatCents(original)
                next.unitPriceText = next.exactUnitText(total: original, qty: qty)
                next.finalEntered = false
                next.paidSideBasis = .total
            } else if let final {
                next.originalTotalText = BillPricing.formatCents(final)
                next.originalUnitText = next.exactUnitText(total: final, qty: qty)
                next.originalEntered = false
                next.originalSideBasis = .total
            }
            return next
        }
        let noPrices = trimmedEmpty(next.originalTotalText) && trimmedEmpty(next.finalTotalText)
        next.discountEntered = true
        next.discountPending = noPrices
        next.discountPendingSide = nil
        guard let discount = BillPricing.parseCents(text) else { return next }
        let original = BillPricing.parseCents(next.originalTotalText).flatMap { $0 > 0 ? $0 : nil }
        let final = BillPricing.parseCents(next.finalTotalText)
        let anchorOriginal: Bool
        if next.lastPrice == .final && final != nil {
            anchorOriginal = false
        } else if original != nil {
            anchorOriginal = true
        } else {
            anchorOriginal = false
        }
        if anchorOriginal, let original {
            if discount <= original {
                let newFinal = original - discount
                next.finalTotalText = BillPricing.formatCents(newFinal)
                next.unitPriceText = next.exactUnitText(total: newFinal, qty: qty)
                next.rateText = BillPricing.rateInput(original: original, final: newFinal)
                next.finalEntered = false
                next.paidSideBasis = .total
            } else {
                next.rateText = ""
                next.error = .amountOutOfRange
            }
        } else if let final {
            guard let newOriginal = BillPricing.sum(final, discount) else {
                next.error = .amountOverflow
                return next
            }
            if newOriginal <= 0 {
                next.originalTotalText = ""
                next.originalUnitText = ""
                next.rateText = ""
                next.originalEntered = false
                next.originalSideBasis = .total
            } else {
                next.originalTotalText = BillPricing.formatCents(newOriginal)
                next.originalUnitText = next.exactUnitText(total: newOriginal, qty: qty)
                next.rateText = BillPricing.rateInput(original: newOriginal, final: final)
                next.originalEntered = false
                next.originalSideBasis = .total
            }
        }
        return next
    }

    func editingRate(_ text: String) -> BillPricingDraft {
        var next = self
        next.rateText = text
        next.settleQuantityDerived()
        guard billType == .expense else { return next }
        if trimmedEmpty(text) { return next }
        guard let rate = BillPricing.discountRateFraction(text) else { return next }
        next.error = nil
        let qty = next.quantity
        if next.originalEntered || (!next.finalEntered && !trimmedEmpty(next.originalTotalText)) {
            guard let original = BillPricing.parseCents(next.originalTotalText), original > 0,
                  let final = BillPricing.finalCents(original: original, rateFraction: rate) else { return next }
            let discount = original - final
            next.finalTotalText = BillPricing.formatCents(final)
            next.discountText = discount > 0 ? BillPricing.formatCents(discount) : ""
            next.unitPriceText = next.exactUnitText(total: final, qty: qty)
            next.discountEntered = discount > 0
            next.finalEntered = false
            next.paidSideBasis = .total
            next.discountPending = false
            next.discountPendingSide = nil
            return next
        }
        if next.finalEntered {
            guard let final = BillPricing.parseCents(next.finalTotalText), final > 0 else { return next }
            if rate == 0 {
                next.error = .amountOutOfRange
                return next
            }
            guard let original = BillPricing.originalFromFinal(final: final, rateFraction: rate) else {
                next.error = .amountOverflow
                return next
            }
            let discount = original - final
            next.originalTotalText = BillPricing.formatCents(original)
            next.originalUnitText = next.exactUnitText(total: original, qty: qty)
            next.discountText = discount > 0 ? BillPricing.formatCents(discount) : ""
            next.originalEntered = false
            next.discountEntered = false
            next.originalSideBasis = .total
            next.discountPending = false
            next.discountPendingSide = nil
        }
        return next
    }

    func editingQuantity(_ text: String) -> BillPricingDraft {
        var next = self
        next.quantityText = text
        next.error = nil
        if trimmedEmpty(text) {
            next.quantityDerived = true
            next.reverseQuantityField = nil
            return next
        }
        guard let qty = BillPricing.quantity(text) else {
            next.quantityDerived = false
            next.reverseQuantityField = nil
            return next
        }
        next.quantityDerived = false
        next.reverseQuantityField = nil
        if billType != .expense {
            if next.paidSideBasis == .unit, !trimmedEmpty(next.unitPriceText) {
                guard let unit = BillPricing.parseCents(next.unitPriceText) else {
                    next.finalTotalText = ""
                    next.error = .amountOutOfRange
                    return next
                }
                guard let final = BillPricing.total(unit: unit, quantity: qty) else {
                    next.finalTotalText = ""
                    next.error = .amountOverflow
                    return next
                }
                next.finalTotalText = BillPricing.formatCents(final)
                next.finalEntered = true
            } else {
                next.unitPriceText = next.exactUnitText(total: BillPricing.parseCents(next.finalTotalText), qty: qty)
            }
            return next
        }
        var originalScaled = false
        if next.originalSideBasis == .unit, !trimmedEmpty(next.originalUnitText) {
            guard let origUnit = BillPricing.parseCents(next.originalUnitText) else {
                next.originalTotalText = ""
                next.rateText = ""
                next.error = .amountOutOfRange
                return next
            }
            guard let original = BillPricing.total(unit: origUnit, quantity: qty) else {
                next.originalTotalText = ""
                next.rateText = ""
                next.error = .amountOverflow
                return next
            }
            next.originalTotalText = BillPricing.formatCents(original)
            next.originalEntered = true
            originalScaled = true
        }
        if next.paidSideBasis == .unit, !trimmedEmpty(next.unitPriceText) {
            guard let unit = BillPricing.parseCents(next.unitPriceText) else {
                next.finalTotalText = ""
                next.rateText = ""
                next.error = .amountOutOfRange
                return next
            }
            guard let final = BillPricing.total(unit: unit, quantity: qty) else {
                next.finalTotalText = ""
                next.rateText = ""
                next.error = .amountOverflow
                return next
            }
            next.finalTotalText = BillPricing.formatCents(final)
            next.finalEntered = true
            if next.originalEntered {
                let original = BillPricing.parseCents(next.originalTotalText)
                if !originalScaled { next.originalUnitText = next.exactUnitText(total: original, qty: qty) }
                if let original, original > 0, final <= original {
                    let discount = original - final
                    next.discountText = discount > 0 ? BillPricing.formatCents(discount) : ""
                    next.rateText = BillPricing.rateInput(original: original, final: final)
                    next.discountEntered = false
                } else {
                    next.discountText = ""
                    next.rateText = ""
                    next.error = original != nil ? .amountOutOfRange : nil
                }
            } else if next.discountEntered, let discount = next.discountCents() {
                guard let original = BillPricing.sum(final, discount) else {
                    next.error = .amountOverflow
                    return next
                }
                if original > 0 {
                    next.originalTotalText = BillPricing.formatCents(original)
                    next.originalUnitText = next.exactUnitText(total: original, qty: qty)
                    next.rateText = BillPricing.rateInput(original: original, final: final)
                    next.originalEntered = false
                    next.originalSideBasis = .total
                }
            } else {
                let rate = !trimmedEmpty(next.rateText) ? BillPricing.discountRateFraction(next.rateText) : nil
                if let rate, rate > 0, final > 0 {
                    guard let derivedOriginal = BillPricing.originalFromFinal(final: final, rateFraction: rate) else {
                        next.error = .amountOverflow
                        return next
                    }
                    let discount = derivedOriginal - final
                    next.originalTotalText = BillPricing.formatCents(derivedOriginal)
                    next.originalUnitText = next.exactUnitText(total: derivedOriginal, qty: qty)
                    next.discountText = discount > 0 ? BillPricing.formatCents(discount) : ""
                    next.originalEntered = false
                    next.originalSideBasis = .total
                } else {
                    next.originalTotalText = ""
                    next.originalUnitText = ""
                    next.discountText = ""
                    next.rateText = ""
                    next.originalEntered = false
                    next.originalSideBasis = .total
                }
            }
            return next
        }
        if originalScaled, let original = BillPricing.parseCents(next.originalTotalText), original > 0 {
            if next.discountEntered {
                if let discount = next.discountCents(), discount <= original {
                    let final = original - discount
                    next.finalTotalText = BillPricing.formatCents(final)
                    next.unitPriceText = next.exactUnitText(total: final, qty: qty)
                    next.rateText = BillPricing.rateInput(original: original, final: final)
                    next.finalEntered = false
                    next.paidSideBasis = .total
                } else {
                    next.rateText = ""
                    next.error = next.discountCents() != nil ? .amountOutOfRange : nil
                }
            } else if next.finalEntered {
                let final = BillPricing.parseCents(next.finalTotalText)
                next.unitPriceText = next.exactUnitText(total: final, qty: qty)
                if let final, final <= original {
                    let discount = original - final
                    next.discountText = discount > 0 ? BillPricing.formatCents(discount) : ""
                    next.rateText = BillPricing.rateInput(original: original, final: final)
                    next.discountEntered = false
                } else {
                    next.discountText = ""
                    next.rateText = ""
                    next.error = final != nil ? .amountOutOfRange : nil
                }
            } else {
                next.discountText = ""
                next.unitPriceText = ""
                next.rateText = ""
                next.finalEntered = false
                next.discountEntered = false
                next.paidSideBasis = .total
            }
            return next
        }
        next.originalUnitText = next.exactUnitText(total: next.effectiveOriginalTotalCents, qty: qty)
        next.unitPriceText = next.exactUnitText(total: BillPricing.parseCents(next.finalTotalText), qty: qty)
        return next
    }

    func changingBillType(_ type: BillType) -> BillPricingDraft {
        guard type != billType else { return self }
        let total = (normalizedAmounts?.final ?? BillPricing.parseCents(finalTotalText)).flatMap { $0 > 0 ? $0 : nil }
        let qty = quantity
        let totalText = total.map(BillPricing.formatCents) ?? ""
        let unitText = exactUnitText(total: total, qty: qty)
        return BillPricingDraft(
            billType: type,
            quantityText: quantityText,
            originalTotalText: type == .expense ? totalText : "",
            originalUnitText: type == .expense ? unitText : "",
            finalTotalText: totalText,
            unitPriceText: unitText,
            discountText: "",
            rateText: "",
            originalEntered: type == .expense && !totalText.isEmpty,
            discountEntered: false,
            finalEntered: !totalText.isEmpty,
            originalSideBasis: .total,
            paidSideBasis: .total,
            quantityDerived: false,
            error: nil,
            lastPrice: type == .expense && !totalText.isEmpty ? .original : nil,
            discountPending: false,
            discountPendingSide: nil,
            source: nil,
            isDuplicate: isDuplicate
        )
    }
}
