package imehc.recoow.core.domain.bills

import java.math.BigDecimal
import java.math.RoundingMode

enum class BillPricingMode(val wire: String) { TOTAL_DISCOUNT("totalDiscount"), UNIT_PRICE("unitPrice") }

/** 单价/总价轴的当前主输入来源：决定修改数量时是按单价缩放还是固定总价刷新单价。 */
enum class PricingSideBasis { TOTAL, UNIT }

/** 金额输入错误分类；存在错误时禁止保存，但不清空用户已填写的其他字段。 */
enum class BillPricingError { QUANTITY_NOT_DIVISIBLE, AMOUNT_OUT_OF_RANGE, AMOUNT_OVERFLOW }

/** 账单金额与数量的基础精确整数分运算。 */
object BillPricing {
    fun quantity(text: String): Long? = text.trim().takeIf { it.matches(Regex("[0-9]+")) }
        ?.toLongOrNull()?.takeIf { it > 0 }

    fun total(unit: Long, quantity: Long): Long? = if (unit < 0 || quantity <= 0) null
        else runCatching { Math.multiplyExact(unit, quantity) }.getOrNull()

    fun sum(a: Long, b: Long): Long? = if (a < 0 || b < 0) null
        else runCatching { Math.addExact(a, b) }.getOrNull()

    fun exactUnit(total: Long, quantity: Long): Long? =
        if (total >= 0 && quantity > 0 && total % quantity == 0L) total / quantity else null

    /** 不能整除时提供四舍五入的约算单价仅作参考展示，不写入持久化单价字段。 */
    fun approxUnit(total: Long, quantity: Long): Long? =
        if (total >= 0 && quantity > 0 && total % quantity != 0L) {
            BigDecimal.valueOf(total).divide(BigDecimal.valueOf(quantity), 0, RoundingMode.HALF_UP).longValueExact()
        } else null

    fun exactQuantity(total: Long, unit: Long): Long? =
        if (total > 0 && unit > 0 && total % unit == 0L) total / unit else null

    fun amounts(originalUnit: Long, quantity: Long, mode: BillPricingMode,
        discount: Long = 0, unit: Long? = null): BillAmounts? {
        val original = total(originalUnit, quantity)?.takeIf { it > 0 } ?: return null
        val final = when (mode) {
            BillPricingMode.TOTAL_DISCOUNT -> if (discount in 0..original) original - discount else return null
            BillPricingMode.UNIT_PRICE -> total(unit ?: return null, quantity) ?: return null
        }
        return BillAmounts(original, original - final, final).takeIf { it.valid(BillType.EXPENSE) }
    }
}
