package imehc.recoow.core.domain.bills

enum class BillPricingMode(val wire: String) { TOTAL_DISCOUNT("totalDiscount"), UNIT_PRICE("unitPrice") }

/** 先计算原价合计，再按明确的优惠方式结算；整单实付不反除成有误差的单价。 */
object BillPricing {
    fun quantity(text: String): Long? = text.trim().takeIf { it.matches(Regex("[0-9]+")) }
        ?.toLongOrNull()?.takeIf { it > 0 }

    fun total(unit: Long, quantity: Long): Long? = if (unit < 0 || quantity <= 0) null
        else runCatching { Math.multiplyExact(unit, quantity) }.getOrNull()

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
