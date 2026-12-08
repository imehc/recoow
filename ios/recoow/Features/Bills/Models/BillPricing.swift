import Foundation

nonisolated enum BillPricingMode: String, CaseIterable {
    case totalDiscount
    case unitPrice
}

/// 优惠方式决定计算基准，整单实付不反除成有误差的单价。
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
}
