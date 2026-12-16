package imehc.recoow.core.domain.bills

import java.io.Serializable
import java.math.BigInteger
import java.time.Instant
import java.time.ZoneId
import java.util.UUID
import kotlinx.coroutines.flow.Flow

enum class BillType(val wire: String) { EXPENSE("expense"), INCOME("income"), STORED_VALUE_USE("storedValueUse") }
enum class Settlement(val wire: String) { ACTIVE("active"), REDEEMED("redeemed"), REFUNDED("refunded") }
enum class PaymentMethod(val wire: String) { WECHAT("wechat"), ALIPAY("alipay"), DOUYIN("douyinPay"), UNION_PAY("unionPay"), BANK_CARD("bankCard"), CASH("cash"), CREDIT_CARD("creditCard"), OTHER("other") }
enum class AccountKind(val wire: String) { TRANSIT("transitCard"), MEAL("mealCard"), MEMBERSHIP("membershipCard"), GIFT("giftCard"), PHONE("phoneBalance"), OTHER("other") }
val expenseCategories = listOf("dining", "shopping", "transport", "groupBuy", "housing", "utility", "entertainment", "medical", "learning", "social", "other")
val incomeCategories = listOf("salary", "bonus", "investmentDividend", "appPayout", "partTime", "reimbursement", "refund", "other")

data class BillAmounts(val original: Long, val discount: Long, val final: Long) : Serializable {
    fun valid(type: BillType) = original > 0 && final in 0..original && discount == original - final &&
        (type == BillType.EXPENSE || final > 0 && original == final && discount == 0L)
}

data class BillRecord(val id: String, val revision: String, val title: String, val amounts: BillAmounts,
    val type: BillType, val category: String, val payment: PaymentMethod, val occurredAt: Long,
    val note: String? = null, val startLocation: String? = null, val endLocation: String? = null,
    val transportLines: String? = null, val utilityAccountNumber: String? = null,
    val settlement: Settlement = Settlement.ACTIVE, val validUntil: Long? = null, val redeemedAt: Long? = null,
    val refundReason: String? = null, val accountId: String? = null, val imageAssetId: String? = null,
    val hasImage: Boolean = false, val effects: Map<String, Long> = emptyMap(), val deleted: Boolean = false,
    val quantity: Long = 1, val originalUnitPrice: Long? = null, val unitPrice: Long? = null,
    val pricingMode: BillPricingMode = BillPricingMode.TOTAL_DISCOUNT) {
    val isGroupBuy get() = type == BillType.EXPENSE && category == "groupBuy"
    fun expired(now: Long) = isGroupBuy && settlement == Settlement.ACTIVE && validUntil?.let { it < now } == true
    fun voided(now: Long) = settlement == Settlement.REFUNDED || expired(now)
    fun canRedeem(now: Long) = !deleted && isGroupBuy && settlement == Settlement.ACTIVE && !expired(now)
    fun canRefund(now: Long) = !deleted && settlement == Settlement.ACTIVE && !expired(now)
    fun countedAmount(now: Long) = if (deleted || voided(now)) 0 else amounts.final
    fun countedDiscount(now: Long) = if (deleted || voided(now)) 0 else amounts.discount
    fun balanceDelta(now: Long): Long = if (accountId == null || deleted || voided(now)) 0 else when (type) {
        BillType.EXPENSE -> amounts.original
        BillType.STORED_VALUE_USE -> -amounts.final
        BillType.INCOME -> 0
    }
}

data class StoredValueAccount(val id: String, val revision: String, val name: String, val kind: AccountKind,
    val balance: Long, val note: String? = null, val references: Int = 0)

enum class BillImageEdit { KEEP, CLEAR, ASSET, FILE }
enum class PriceSide { ORIGINAL, FINAL }
data class BillPricingSource(val quantity: Long, val type: BillType, val input: AmountInput,
    val totals: BillAmounts, val mode: BillPricingMode, val originalUnitPrice: Long?, val unitPrice: Long?) : Serializable
data class BillDraft(val id: String = UUID.randomUUID().toString(), val revision: String? = null,
    val title: String = "", val amounts: AmountInput = AmountInput(), val type: BillType = BillType.EXPENSE,
    val category: String = "dining", val payment: PaymentMethod = PaymentMethod.WECHAT,
    val occurredAt: Long = System.currentTimeMillis(), val note: String = "", val start: String = "", val end: String = "",
    val lines: String = "", val utilityNumber: String = "", val validUntil: Long? = null,
    val recharge: Boolean = false, val accountId: String? = null, val imageEdit: BillImageEdit = BillImageEdit.KEEP,
    val imageAssetId: String? = null, val imageFile: String? = null, val imageSourceId: String? = null,
    val hasImage: Boolean = false, val quantity: String = "1",
    val pricingMode: BillPricingMode = BillPricingMode.TOTAL_DISCOUNT,
    val sourcePricing: BillPricingSource? = null,
    val originalEntered: Boolean = false,
    val discountEntered: Boolean = false,
    val finalEntered: Boolean = false,
    val originalSideBasis: PricingSideBasis = PricingSideBasis.TOTAL,
    val paidSideBasis: PricingSideBasis = PricingSideBasis.TOTAL,
    val quantityDerived: Boolean = false,
    val pricingError: BillPricingError? = null,
    val lastPrice: PriceSide? = null,
    val discountPending: Boolean = false,
    val discountPendingSide: PriceSide? = null,
    private val isDuplicate: Boolean = false) : Serializable {
    val count get() = BillPricing.quantity(quantity)
    val showUnitFields get() = (count ?: 0L) > 1L || quantity.isBlank() || quantityDerived
    val rateInvalid get() = type == BillType.EXPENSE && amounts.rate.isNotBlank() && BillMoney.rate(amounts.rate) == null
    private fun discountCents(text: String = amounts.discount): Long? =
        if (text.isBlank()) 0L else BillMoney.cents(text)
    val effectiveOriginalTotal get(): Long? {
        if (type != BillType.EXPENSE) return BillMoney.cents(amounts.final)?.takeIf { it > 0 }
        if (amounts.original.isNotBlank()) return BillMoney.cents(amounts.original)?.takeIf { it > 0 }
        if (amounts.discount.isBlank() && amounts.final.isNotBlank()) return BillMoney.cents(amounts.final)?.takeIf { it > 0 }
        return null
    }
    val implicitOriginalPlaceholder get(): Long? =
        if (type == BillType.EXPENSE && amounts.original.isBlank() && amounts.discount.isBlank() && amounts.final.isNotBlank())
            BillMoney.cents(amounts.final)?.takeIf { it > 0 } else null
    val implicitFinalPlaceholder get(): Long? =
        if (type == BillType.EXPENSE && amounts.final.isBlank() && amounts.discount.isBlank() && amounts.original.isNotBlank())
            BillMoney.cents(amounts.original)?.takeIf { it > 0 } else null
    val approxOriginalUnit get(): Long? {
        val qty = count?.takeIf { it > 1L } ?: return null
        if (type != BillType.EXPENSE || amounts.originalUnit.isNotBlank()) return null
        val total = effectiveOriginalTotal ?: return null
        return BillPricing.approxUnit(total, qty)
    }
    val approxUnitPrice get(): Long? {
        val qty = count?.takeIf { it > 1L } ?: return null
        if (amounts.unitPrice.isNotBlank()) return null
        val total = BillMoney.cents(amounts.final) ?: return null
        return BillPricing.approxUnit(total, qty)
    }
    val keepsSourcePricing get() = sourcePricing?.let {
        count == it.quantity && type == it.type && amounts == it.input && pricingError == null && !rateInvalid
    } == true
    val savedOriginalUnit get(): Long? {
        if (keepsSourcePricing) return sourcePricing!!.originalUnitPrice
        val qty = count ?: return null
        val total = values()?.let { if (type == BillType.EXPENSE) it.original else it.final } ?: return null
        return BillPricing.exactUnit(total, qty)
    }
    val savedUnitPrice get(): Long? {
        if (keepsSourcePricing) return if (type == BillType.EXPENSE) sourcePricing!!.unitPrice else null
        if (type != BillType.EXPENSE) return null
        val qty = count?.takeIf { it > 1L } ?: return null
        if (paidSideBasis != PricingSideBasis.UNIT) return null
        val final = values()?.final ?: return null
        return BillPricing.exactUnit(final, qty)
    }
    val savedPricingMode get(): BillPricingMode = when {
        keepsSourcePricing -> sourcePricing!!.mode
        type == BillType.EXPENSE && (count ?: 1L) > 1L && paidSideBasis == PricingSideBasis.UNIT && savedUnitPrice != null ->
            BillPricingMode.UNIT_PRICE
        else -> BillPricingMode.TOTAL_DISCOUNT
    }
    val originalTotal get(): Long? = effectiveOriginalTotal

    fun values(): BillAmounts? {
        if (keepsSourcePricing) return sourcePricing!!.totals
        if (pricingError != null || rateInvalid) return null
        val qty = count ?: return null
        if (amounts.unitPrice.isNotBlank()) {
            val u = BillMoney.cents(amounts.unitPrice) ?: return null
            if (BillPricing.total(u, qty) == null) return null
        }
        if (type != BillType.EXPENSE) {
            val final = BillMoney.cents(amounts.final)?.takeIf { it > 0 } ?: return null
            return BillAmounts(final, 0, final)
        }
        if (amounts.originalUnit.isNotBlank()) {
            val u = BillMoney.cents(amounts.originalUnit) ?: return null
            if (BillPricing.total(u, qty) == null) return null
        }
        val final = if (amounts.final.isBlank() && amounts.discount.isBlank() && amounts.original.isNotBlank())
            BillMoney.cents(amounts.original) else BillMoney.cents(amounts.final)
        final ?: return null
        val original = if (amounts.original.isBlank() && amounts.discount.isBlank()) final
        else BillMoney.cents(amounts.original) ?: return null
        if (original <= 0L || final < 0L || final > original) return null
        val discount = if (amounts.discount.isBlank()) original - final
        else BillMoney.cents(amounts.discount) ?: return null
        if (discount < 0L || discount != original - final) return null
        return BillAmounts(original, discount, final).takeIf { it.valid(type) }
    }

    private fun exactUnitText(total: Long?, qty: Long?): String =
        if (total != null && qty != null && qty > 0L) BillPricing.exactUnit(total, qty)?.let(BillMoney::input).orEmpty() else ""

    private fun applyFromOriginal(original: Long, keepOriginalUnit: Boolean): BillDraft {
        val qty = count
        val updatedUnit = if (keepOriginalUnit) amounts.originalUnit else exactUnitText(original, qty)
        val base = copy(
            amounts = amounts.copy(originalUnit = updatedUnit),
            originalEntered = true,
            pricingError = null,
        )
        if (isDuplicate) {
            val discount = base.discountCents()
            return if (discount != null && discount <= original) {
                val final = original - discount
                base.copy(
                    amounts = base.amounts.copy(
                        final = BillMoney.input(final),
                        unitPrice = exactUnitText(final, qty),
                        rate = BillMoney.rateInput(original, final),
                    ),
                    finalEntered = false,
                    discountEntered = true,
                    paidSideBasis = PricingSideBasis.TOTAL,
                )
            } else {
                base.copy(
                    amounts = base.amounts.copy(rate = ""),
                    pricingError = if (discount != null) BillPricingError.AMOUNT_OUT_OF_RANGE else null,
                )
            }
        }
        return when {
            base.finalEntered && base.amounts.final.isNotBlank() -> {
                val final = BillMoney.cents(base.amounts.final)
                if (final != null && final <= original) {
                    val discount = original - final
                    base.copy(
                        amounts = base.amounts.copy(
                            discount = if (discount > 0L) BillMoney.input(discount) else "",
                            rate = BillMoney.rateInput(original, final),
                        ),
                        discountEntered = false,
                    )
                } else {
                    base.copy(
                        amounts = base.amounts.copy(discount = "", rate = ""),
                        discountEntered = false,
                        pricingError = if (final != null) BillPricingError.AMOUNT_OUT_OF_RANGE else null,
                    )
                }
            }
            base.discountPending -> {
                val discount = base.discountCents()
                if (discount != null && discount <= original) {
                    val final = original - discount
                    base.copy(
                        amounts = base.amounts.copy(
                            final = BillMoney.input(final),
                            unitPrice = exactUnitText(final, qty),
                            rate = BillMoney.rateInput(original, final),
                        ),
                        finalEntered = false,
                        paidSideBasis = PricingSideBasis.TOTAL,
                    )
                } else {
                    base.copy(
                        amounts = base.amounts.copy(rate = ""),
                        pricingError = if (discount != null) BillPricingError.AMOUNT_OUT_OF_RANGE else null,
                    )
                }
            }
            base.amounts.final.isNotBlank() -> {
                val final = BillMoney.cents(base.amounts.final)
                if (final != null && final <= original) {
                    val discount = original - final
                    base.copy(
                        amounts = base.amounts.copy(
                            discount = if (discount > 0L) BillMoney.input(discount) else "",
                            rate = BillMoney.rateInput(original, final),
                        ),
                        discountEntered = false,
                        finalEntered = true,
                    )
                } else {
                    base.copy(
                        amounts = base.amounts.copy(discount = "", rate = ""),
                        discountEntered = false,
                        pricingError = if (final != null) BillPricingError.AMOUNT_OUT_OF_RANGE else null,
                    )
                }
            }
            else -> base.copy(
                amounts = base.amounts.copy(discount = "", unitPrice = "", rate = ""),
                finalEntered = false,
                discountEntered = false,
                paidSideBasis = PricingSideBasis.TOTAL,
            )
        }
    }

    private fun applyFromFinal(final: Long, keepUnitPrice: Boolean): BillDraft {
        val qty = count
        val updatedUnit = if (keepUnitPrice) amounts.unitPrice else exactUnitText(final, qty)
        val base = copy(
            amounts = amounts.copy(unitPrice = updatedUnit),
            finalEntered = true,
            pricingError = null,
        )
        if (isDuplicate) {
            val discount = base.discountCents() ?: return base
            val original = BillPricing.sum(final, discount)
                ?: return base.copy(pricingError = BillPricingError.AMOUNT_OVERFLOW)
            return if (original <= 0L) base.copy(
                amounts = base.amounts.copy(original = "", originalUnit = "", rate = ""),
                originalEntered = false,
                originalSideBasis = PricingSideBasis.TOTAL,
            ) else base.copy(
                amounts = base.amounts.copy(
                    original = BillMoney.input(original),
                    originalUnit = exactUnitText(original, qty),
                    rate = BillMoney.rateInput(original, final),
                ),
                originalEntered = false,
                discountEntered = true,
                originalSideBasis = PricingSideBasis.TOTAL,
            )
        }
        return when {
            base.originalEntered && base.amounts.original.isNotBlank() -> {
                val original = BillMoney.cents(base.amounts.original)
                if (original != null && original > 0L && final <= original) {
                    val discount = original - final
                    base.copy(
                        amounts = base.amounts.copy(
                            discount = if (discount > 0L) BillMoney.input(discount) else "",
                            rate = BillMoney.rateInput(original, final),
                        ),
                        discountEntered = false,
                    )
                } else {
                    base.copy(
                        amounts = base.amounts.copy(discount = "", rate = ""),
                        discountEntered = false,
                        pricingError = if (original != null) BillPricingError.AMOUNT_OUT_OF_RANGE else null,
                    )
                }
            }
            base.discountPending -> {
                val discount = base.discountCents() ?: return base
                val original = BillPricing.sum(final, discount)
                if (original == null) base.copy(pricingError = BillPricingError.AMOUNT_OVERFLOW)
                else if (original <= 0L) base.copy(
                    amounts = base.amounts.copy(original = "", originalUnit = "", rate = ""),
                    originalEntered = false,
                    originalSideBasis = PricingSideBasis.TOTAL,
                ) else base.copy(
                    amounts = base.amounts.copy(
                        original = BillMoney.input(original),
                        originalUnit = exactUnitText(original, qty),
                        rate = BillMoney.rateInput(original, final),
                    ),
                    originalEntered = false,
                    originalSideBasis = PricingSideBasis.TOTAL,
                )
            }
            base.amounts.original.isNotBlank() -> {
                val original = BillMoney.cents(base.amounts.original)
                if (original != null && original > 0L && final <= original) {
                    val discount = original - final
                    base.copy(
                        amounts = base.amounts.copy(
                            discount = if (discount > 0L) BillMoney.input(discount) else "",
                            rate = BillMoney.rateInput(original, final),
                        ),
                        discountEntered = false,
                        originalEntered = true,
                    )
                } else {
                    base.copy(
                        amounts = base.amounts.copy(discount = "", rate = ""),
                        discountEntered = false,
                        pricingError = if (original != null) BillPricingError.AMOUNT_OUT_OF_RANGE else null,
                    )
                }
            }
            else -> base.copy(
                amounts = base.amounts.copy(
                    original = "",
                    originalUnit = "",
                    discount = "",
                    rate = "",
                ),
                originalEntered = false,
                discountEntered = false,
                originalSideBasis = PricingSideBasis.TOTAL,
            )
        }
    }

    private fun shouldReverseQuantity(field: AmountField): Boolean =
        quantity.isBlank() || (quantityDerived && amounts.last == field)

    private fun keepDiscountForPriceEdit(original: Boolean): BillDraft {
        if (!isDuplicate) return this
        // 复制草稿改价时，优惠金额固定，另一侧价格由当前输入推算。
        return if (original) copy(discountEntered = true, finalEntered = false)
        else copy(discountEntered = true, originalEntered = false)
    }

    // 清空原价或实付时保留另一侧价格并清空优惠；复制草稿的固定优惠随之失效，重新输入后按普通规则重算优惠。
    private fun clearDerivedWhenOriginalCleared(draft: BillDraft): BillDraft = draft.copy(
        amounts = draft.amounts.copy(
            original = "",
            originalUnit = "",
            discount = "",
            rate = "",
        ),
        originalEntered = false,
        discountEntered = false,
        discountPending = false,
        discountPendingSide = null,
        isDuplicate = false,
    )

    private fun clearDerivedWhenFinalCleared(draft: BillDraft): BillDraft = draft.copy(
        amounts = draft.amounts.copy(
            final = "",
            unitPrice = "",
            discount = "",
            rate = "",
        ),
        finalEntered = false,
        discountEntered = false,
        discountPending = false,
        discountPendingSide = null,
        isDuplicate = false,
    )

    fun editAmount(field: AmountField, text: String): BillDraft {
        val settledQtyDerived = if (quantity.isNotBlank() && field != AmountField.ORIGINAL_UNIT && field != AmountField.UNIT_PRICE) false else quantityDerived
        if (type != BillType.EXPENSE) {
            return when (field) {
                AmountField.UNIT_PRICE -> {
                    val reverseQty = shouldReverseQuantity(field)
                    val next = copy(amounts = amounts.copy(unitPrice = text, last = field), pricingError = null)
                    if (reverseQty) {
                        val final = BillMoney.cents(amounts.final)?.takeIf { it > 0L }
                        if (text.isBlank()) return next.copy(quantity = "", quantityDerived = true)
                        val unit = BillMoney.cents(text)?.takeIf { it > 0L }
                        val qty = if (final != null && unit != null) BillPricing.exactQuantity(final, unit) else null
                        if (qty == null) next.copy(quantity = "", quantityDerived = true,
                            pricingError = if (final != null) BillPricingError.QUANTITY_NOT_DIVISIBLE else null)
                        else next.copy(quantity = qty.toString(), quantityDerived = true)
                    } else {
                        val qty = count
                        val basisNext = next.copy(quantityDerived = false, paidSideBasis = PricingSideBasis.UNIT)
                        if (text.isBlank()) return basisNext.copy(
                            amounts = basisNext.amounts.copy(final = ""),
                            finalEntered = false,
                        )
                        val unit = BillMoney.cents(text)
                        val final = if (qty != null && unit != null) BillPricing.total(unit, qty) else null
                        when {
                            unit == null -> basisNext.copy(
                                amounts = basisNext.amounts.copy(final = ""),
                                finalEntered = true,
                                pricingError = BillPricingError.AMOUNT_OUT_OF_RANGE,
                            )
                            qty != null && final == null -> basisNext.copy(
                                amounts = basisNext.amounts.copy(final = ""),
                                finalEntered = true,
                                pricingError = BillPricingError.AMOUNT_OVERFLOW,
                            )
                            final != null -> basisNext.copy(amounts = basisNext.amounts.copy(final = BillMoney.input(final)),
                                finalEntered = true)
                            else -> basisNext.copy(finalEntered = true)
                        }
                    }
                }
                else -> {
                    val final = BillMoney.cents(text)
                    copy(
                        amounts = amounts.copy(
                            final = text,
                            unitPrice = exactUnitText(final, count),
                            last = AmountField.FINAL,
                        ),
                        finalEntered = text.isNotBlank(),
                        paidSideBasis = PricingSideBasis.TOTAL,
                        quantityDerived = settledQtyDerived,
                        pricingError = null,
                    )
                }
            }
        }
        return when (field) {
            AmountField.ORIGINAL -> {
                val base = copy(
                    amounts = amounts.copy(original = text, last = field),
                    originalSideBasis = PricingSideBasis.TOTAL,
                    quantityDerived = settledQtyDerived,
                    pricingError = null,
                    lastPrice = PriceSide.ORIGINAL,
                ).let { if (text.isBlank()) it else it.keepDiscountForPriceEdit(original = true) }
                val next = if (base.discountPending) when (base.discountPendingSide) {
                    null -> base.copy(discountPendingSide = PriceSide.ORIGINAL)
                    PriceSide.FINAL -> base.copy(discountPending = false, discountPendingSide = null)
                    else -> base
                } else base
                if (text.isBlank()) {
                    clearDerivedWhenOriginalCleared(next)
                } else {
                    val original = BillMoney.cents(text)
                    if (original == null || original <= 0L) {
                        next.copy(
                            amounts = next.amounts.copy(originalUnit = "", rate = ""),
                            originalEntered = true,
                        )
                    } else next.applyFromOriginal(original, keepOriginalUnit = false)
                }
            }
            AmountField.ORIGINAL_UNIT -> {
                val reverseQty = shouldReverseQuantity(field)
                val next = copy(amounts = amounts.copy(originalUnit = text, last = field), pricingError = null)
                if (reverseQty) {
                    val original = effectiveOriginalTotal
                    if (text.isBlank()) return next.copy(quantity = "", quantityDerived = true, amounts = next.amounts.copy(unitPrice = ""))
                    val unit = BillMoney.cents(text)?.takeIf { it > 0L }
                    val qty = if (original != null && unit != null) BillPricing.exactQuantity(original, unit) else null
                    if (qty == null) {
                        next.copy(
                            quantity = "",
                            quantityDerived = true,
                            amounts = next.amounts.copy(unitPrice = ""),
                            pricingError = if (original != null) BillPricingError.QUANTITY_NOT_DIVISIBLE else null,
                        )
                    } else {
                        val final = BillMoney.cents(next.amounts.final)
                        next.copy(
                            quantity = qty.toString(),
                            quantityDerived = true,
                            amounts = next.amounts.copy(unitPrice = exactUnitText(final, qty)),
                        )
                    }
                } else {
                    val qty = count
                    var basisNext = next.copy(
                        originalSideBasis = PricingSideBasis.UNIT,
                        quantityDerived = false,
                        lastPrice = PriceSide.ORIGINAL,
                    ).let { if (text.isBlank()) it else it.keepDiscountForPriceEdit(original = true) }
                    if (basisNext.discountPending) when (basisNext.discountPendingSide) {
                        null -> basisNext = basisNext.copy(discountPendingSide = PriceSide.ORIGINAL)
                        PriceSide.FINAL -> basisNext = basisNext.copy(discountPending = false, discountPendingSide = null)
                        else -> Unit
                    }
                    if (text.isBlank()) {
                        clearDerivedWhenOriginalCleared(basisNext)
                    } else {
                        val unit = BillMoney.cents(text)
                        val original = if (qty != null && unit != null) BillPricing.total(unit, qty) else null
                        when {
                            unit == null -> basisNext.copy(
                                amounts = basisNext.amounts.copy(original = "", rate = ""),
                                originalEntered = true,
                                pricingError = BillPricingError.AMOUNT_OUT_OF_RANGE,
                            )
                            qty != null && original == null -> basisNext.copy(
                                amounts = basisNext.amounts.copy(original = "", rate = ""),
                                originalEntered = true,
                                pricingError = BillPricingError.AMOUNT_OVERFLOW,
                            )
                            original != null && original > 0L -> basisNext.copy(
                                amounts = basisNext.amounts.copy(original = BillMoney.input(original)),
                            ).applyFromOriginal(original, keepOriginalUnit = true)
                            else -> basisNext.copy(
                                amounts = basisNext.amounts.copy(original = original?.let(BillMoney::input).orEmpty(), rate = ""),
                                originalEntered = true,
                            )
                        }
                    }
                }
            }
            AmountField.FINAL -> {
                val base = copy(
                    amounts = amounts.copy(final = text, last = field),
                    paidSideBasis = PricingSideBasis.TOTAL,
                    quantityDerived = settledQtyDerived,
                    pricingError = null,
                    lastPrice = PriceSide.FINAL,
                ).let { if (text.isBlank()) it else it.keepDiscountForPriceEdit(original = false) }
                val next = if (base.discountPending) when (base.discountPendingSide) {
                    null -> base.copy(discountPendingSide = PriceSide.FINAL)
                    PriceSide.ORIGINAL -> base.copy(discountPending = false, discountPendingSide = null)
                    else -> base
                } else base
                if (text.isBlank()) {
                    clearDerivedWhenFinalCleared(next)
                } else {
                    val final = BillMoney.cents(text)
                    if (final == null) next.copy(amounts = next.amounts.copy(unitPrice = "", rate = ""), finalEntered = true)
                    else next.applyFromFinal(final, keepUnitPrice = false)
                }
            }
            AmountField.UNIT_PRICE -> {
                val reverseQty = shouldReverseQuantity(field)
                val next = copy(amounts = amounts.copy(unitPrice = text, last = field), pricingError = null)
                if (reverseQty) {
                    val final = BillMoney.cents(amounts.final)?.takeIf { it > 0L }
                    if (text.isBlank()) return next.copy(quantity = "", quantityDerived = true, amounts = next.amounts.copy(originalUnit = ""))
                    val unit = BillMoney.cents(text)?.takeIf { it > 0L }
                    val qty = if (final != null && unit != null) BillPricing.exactQuantity(final, unit) else null
                    if (qty == null) {
                        next.copy(
                            quantity = "",
                            quantityDerived = true,
                            amounts = next.amounts.copy(originalUnit = ""),
                            pricingError = if (final != null) BillPricingError.QUANTITY_NOT_DIVISIBLE else null,
                        )
                    } else {
                        val original = effectiveOriginalTotal
                        next.copy(
                            quantity = qty.toString(),
                            quantityDerived = true,
                            amounts = next.amounts.copy(originalUnit = exactUnitText(original, qty)),
                        )
                    }
                } else {
                    val qty = count
                    var basisNext = next.copy(
                        paidSideBasis = PricingSideBasis.UNIT,
                        quantityDerived = false,
                        lastPrice = PriceSide.FINAL,
                    ).let { if (text.isBlank()) it else it.keepDiscountForPriceEdit(original = false) }
                    if (basisNext.discountPending) when (basisNext.discountPendingSide) {
                        null -> basisNext = basisNext.copy(discountPendingSide = PriceSide.FINAL)
                        PriceSide.ORIGINAL -> basisNext = basisNext.copy(discountPending = false, discountPendingSide = null)
                        else -> Unit
                    }
                    if (text.isBlank()) {
                        clearDerivedWhenFinalCleared(basisNext)
                    } else {
                        val unit = BillMoney.cents(text)
                        val final = if (qty != null && unit != null) BillPricing.total(unit, qty) else null
                        when {
                            unit == null -> basisNext.copy(
                                amounts = basisNext.amounts.copy(final = "", rate = ""),
                                finalEntered = true,
                                pricingError = BillPricingError.AMOUNT_OUT_OF_RANGE,
                            )
                            qty != null && final == null -> basisNext.copy(
                                amounts = basisNext.amounts.copy(final = "", rate = ""),
                                finalEntered = true,
                                pricingError = BillPricingError.AMOUNT_OVERFLOW,
                            )
                            final != null -> basisNext.copy(
                                amounts = basisNext.amounts.copy(final = BillMoney.input(final)),
                            ).applyFromFinal(final, keepUnitPrice = true)
                            else -> basisNext.copy(finalEntered = true)
                        }
                    }
                }
            }
            AmountField.DISCOUNT -> {
                val next = copy(
                    amounts = amounts.copy(discount = text, last = field),
                    quantityDerived = settledQtyDerived,
                    pricingError = null,
                )
                val qty = count
                if (text.isBlank()) {
                    val cleared = next.copy(
                        discountEntered = false,
                        discountPending = false,
                        discountPendingSide = null,
                    )
                    val original = BillMoney.cents(cleared.amounts.original)?.takeIf { it > 0L }
                    val final = BillMoney.cents(cleared.amounts.final)
                    return when {
                        original != null && final != null -> {
                            if (cleared.lastPrice == PriceSide.FINAL) cleared.copy(
                                amounts = cleared.amounts.copy(
                                    original = BillMoney.input(final),
                                    originalUnit = exactUnitText(final, qty),
                                    rate = "",
                                ),
                                originalEntered = false,
                                originalSideBasis = PricingSideBasis.TOTAL,
                            ) else cleared.copy(
                                amounts = cleared.amounts.copy(
                                    final = BillMoney.input(original),
                                    unitPrice = exactUnitText(original, qty),
                                    rate = "",
                                ),
                                finalEntered = false,
                                paidSideBasis = PricingSideBasis.TOTAL,
                            )
                        }
                        original != null -> cleared.copy(
                            amounts = cleared.amounts.copy(
                                final = BillMoney.input(original),
                                unitPrice = exactUnitText(original, qty),
                                rate = "",
                            ),
                            finalEntered = false,
                            paidSideBasis = PricingSideBasis.TOTAL,
                        )
                        final != null -> cleared.copy(
                            amounts = cleared.amounts.copy(
                                original = BillMoney.input(final),
                                originalUnit = exactUnitText(final, qty),
                                rate = "",
                            ),
                            originalEntered = false,
                            originalSideBasis = PricingSideBasis.TOTAL,
                        )
                        else -> cleared.copy(amounts = cleared.amounts.copy(rate = ""))
                    }
                }
                val discount = BillMoney.cents(text)
                val noPrices = next.amounts.original.isBlank() && next.amounts.final.isBlank()
                val marked = next.copy(
                    discountEntered = true,
                    discountPending = noPrices,
                    discountPendingSide = null,
                )
                if (discount == null) return marked
                val original = BillMoney.cents(marked.amounts.original)?.takeIf { it > 0L }
                val final = BillMoney.cents(marked.amounts.final)
                val anchorOriginal = if (marked.lastPrice == PriceSide.FINAL && final != null) false else original != null
                return when {
                    anchorOriginal && original != null -> {
                        if (discount <= original) {
                            val newFinal = original - discount
                            marked.copy(
                                amounts = marked.amounts.copy(
                                    final = BillMoney.input(newFinal),
                                    unitPrice = exactUnitText(newFinal, qty),
                                    rate = BillMoney.rateInput(original, newFinal),
                                ),
                                finalEntered = false,
                                paidSideBasis = PricingSideBasis.TOTAL,
                            )
                        } else {
                            marked.copy(
                                amounts = marked.amounts.copy(rate = ""),
                                pricingError = BillPricingError.AMOUNT_OUT_OF_RANGE,
                            )
                        }
                    }
                    final != null -> {
                        val newOriginal = BillPricing.sum(final, discount)
                        when {
                            newOriginal == null -> marked.copy(pricingError = BillPricingError.AMOUNT_OVERFLOW)
                            newOriginal <= 0L -> marked.copy(
                                amounts = marked.amounts.copy(original = "", originalUnit = "", rate = ""),
                                originalEntered = false,
                                originalSideBasis = PricingSideBasis.TOTAL,
                            )
                            else -> marked.copy(
                                amounts = marked.amounts.copy(
                                    original = BillMoney.input(newOriginal),
                                    originalUnit = exactUnitText(newOriginal, qty),
                                    rate = BillMoney.rateInput(newOriginal, final),
                                ),
                                originalEntered = false,
                                originalSideBasis = PricingSideBasis.TOTAL,
                            )
                        }
                    }
                    else -> marked
                }
            }
            AmountField.RATE -> {
                val next = copy(
                    amounts = amounts.copy(rate = text, last = field),
                    quantityDerived = settledQtyDerived,
                )
                if (text.isBlank()) return next
                val rate = BillMoney.rate(text) ?: return next
                val cleared = next.copy(pricingError = null)
                val qty = count
                if (originalEntered || (!finalEntered && amounts.original.isNotBlank())) {
                    val original = BillMoney.cents(cleared.amounts.original)?.takeIf { it > 0L } ?: return cleared
                    val final = BillMoney.final(original, rate)
                    val discount = original - final
                    cleared.copy(
                        amounts = cleared.amounts.copy(
                            final = BillMoney.input(final),
                            discount = if (discount > 0L) BillMoney.input(discount) else "",
                            unitPrice = exactUnitText(final, qty),
                        ),
                        discountEntered = discount > 0L,
                        finalEntered = false,
                        paidSideBasis = PricingSideBasis.TOTAL,
                        discountPending = false,
                        discountPendingSide = null,
                    )
                } else if (finalEntered) {
                    val final = BillMoney.cents(cleared.amounts.final)?.takeIf { it > 0L } ?: return cleared
                    if (rate.compareTo(java.math.BigDecimal.ZERO) == 0) {
                        return cleared.copy(pricingError = BillPricingError.AMOUNT_OUT_OF_RANGE)
                    }
                    val original = BillMoney.originalFromFinal(final, rate)
                        ?: return cleared.copy(pricingError = BillPricingError.AMOUNT_OVERFLOW)
                    val discount = original - final
                    cleared.copy(
                        amounts = cleared.amounts.copy(
                            original = BillMoney.input(original),
                            originalUnit = exactUnitText(original, qty),
                            discount = if (discount > 0L) BillMoney.input(discount) else "",
                        ),
                        originalEntered = false,
                        discountEntered = false,
                        originalSideBasis = PricingSideBasis.TOTAL,
                        discountPending = false,
                        discountPendingSide = null,
                    )
                } else cleared
            }
        }
    }

    fun withQuantity(text: String): BillDraft {
        val next = copy(quantity = text, amounts = amounts.copy(last = AmountField.ORIGINAL), pricingError = null)
        if (text.isBlank()) return next.copy(quantityDerived = true)
        val qty = BillPricing.quantity(text) ?: return next.copy(quantityDerived = false)
        val base = next.copy(quantityDerived = false)
        if (type != BillType.EXPENSE) {
            return if (paidSideBasis == PricingSideBasis.UNIT && amounts.unitPrice.isNotBlank()) {
                val unit = BillMoney.cents(amounts.unitPrice)
                val final = unit?.let { BillPricing.total(it, qty) }
                when {
                    unit == null -> base.copy(amounts = base.amounts.copy(final = ""), pricingError = BillPricingError.AMOUNT_OUT_OF_RANGE)
                    final == null -> base.copy(amounts = base.amounts.copy(final = ""), pricingError = BillPricingError.AMOUNT_OVERFLOW)
                    else -> base.copy(amounts = base.amounts.copy(final = BillMoney.input(final)), finalEntered = true)
                }
            } else {
                val final = BillMoney.cents(amounts.final)
                base.copy(amounts = base.amounts.copy(unitPrice = exactUnitText(final, qty)))
            }
        }
        // 原价侧：若用户以原单价为主则按数量缩放，否则暂缓刷新直到实付侧确定。
        var working = base
        var originalScaled = false
        if (originalSideBasis == PricingSideBasis.UNIT && working.amounts.originalUnit.isNotBlank()) {
            val origUnit = BillMoney.cents(working.amounts.originalUnit)
                ?: return working.copy(amounts = working.amounts.copy(original = "", rate = ""), pricingError = BillPricingError.AMOUNT_OUT_OF_RANGE)
            val original = BillPricing.total(origUnit, qty)
                ?: return working.copy(amounts = working.amounts.copy(original = "", rate = ""), pricingError = BillPricingError.AMOUNT_OVERFLOW)
            working = working.copy(
                amounts = working.amounts.copy(original = BillMoney.input(original)),
                originalEntered = true,
            )
            originalScaled = true
        }
        // 实付侧：若以折后单价为主则按数量缩放；否则按整单优惠或固定实付刷新。
        if (paidSideBasis == PricingSideBasis.UNIT && working.amounts.unitPrice.isNotBlank()) {
            val unit = BillMoney.cents(working.amounts.unitPrice)
                ?: return working.copy(amounts = working.amounts.copy(final = "", rate = ""), pricingError = BillPricingError.AMOUNT_OUT_OF_RANGE)
            val final = BillPricing.total(unit, qty)
                ?: return working.copy(amounts = working.amounts.copy(final = "", rate = ""), pricingError = BillPricingError.AMOUNT_OVERFLOW)
            working = working.copy(
                amounts = working.amounts.copy(final = BillMoney.input(final)),
                finalEntered = true,
            )
            return when {
                working.originalEntered -> {
                    val original = BillMoney.cents(working.amounts.original)
                    if (original != null && original > 0L && final <= original) {
                        val discount = original - final
                        working.copy(
                            amounts = working.amounts.copy(
                                originalUnit = if (originalScaled) working.amounts.originalUnit else exactUnitText(original, qty),
                                discount = if (discount > 0L) BillMoney.input(discount) else "",
                                rate = BillMoney.rateInput(original, final),
                            ),
                            discountEntered = false,
                        )
                    } else {
                        working.copy(
                            amounts = working.amounts.copy(
                                originalUnit = if (originalScaled) working.amounts.originalUnit else exactUnitText(original, qty),
                                discount = "",
                                rate = "",
                            ),
                            pricingError = if (original != null) BillPricingError.AMOUNT_OUT_OF_RANGE else null,
                        )
                    }
                }
                working.discountEntered -> {
                    val discount = working.discountCents()
                    val original = discount?.let { BillPricing.sum(final, it) }
                    when {
                        discount == null -> working
                        original == null -> working.copy(pricingError = BillPricingError.AMOUNT_OVERFLOW)
                        original > 0L -> working.copy(
                            amounts = working.amounts.copy(
                                original = BillMoney.input(original),
                                originalUnit = exactUnitText(original, qty),
                                rate = BillMoney.rateInput(original, final),
                            ),
                            originalEntered = false,
                            originalSideBasis = PricingSideBasis.TOTAL,
                        )
                        else -> working
                    }
                }
                else -> {
                    // 仅由折后单价（或反向折扣）驱动时：若存在有效折扣率则同步重算原价，否则清理过时的派生原价。
                    val rate = working.amounts.rate.takeIf { it.isNotBlank() }?.let(BillMoney::rate)
                    if (rate != null && rate.compareTo(java.math.BigDecimal.ZERO) > 0 && final > 0L) {
                        val derivedOriginal = BillMoney.originalFromFinal(final, rate)
                            ?: return working.copy(pricingError = BillPricingError.AMOUNT_OVERFLOW)
                        val discount = derivedOriginal - final
                        working.copy(
                            amounts = working.amounts.copy(
                                original = BillMoney.input(derivedOriginal),
                                originalUnit = exactUnitText(derivedOriginal, qty),
                                discount = if (discount > 0L) BillMoney.input(discount) else "",
                            ),
                            originalEntered = false,
                            originalSideBasis = PricingSideBasis.TOTAL,
                        )
                    } else {
                        working.copy(
                            amounts = working.amounts.copy(
                                original = "",
                                originalUnit = "",
                                discount = "",
                                rate = "",
                            ),
                            originalEntered = false,
                            originalSideBasis = PricingSideBasis.TOTAL,
                        )
                    }
                }
            }
        }
        if (originalScaled) {
            val original = BillMoney.cents(working.amounts.original)?.takeIf { it > 0L } ?: return working
            return when {
                working.discountEntered -> {
                    val discount = working.discountCents()
                    if (discount != null && discount <= original) {
                        val final = original - discount
                        working.copy(
                            amounts = working.amounts.copy(
                                final = BillMoney.input(final),
                                unitPrice = exactUnitText(final, qty),
                                rate = BillMoney.rateInput(original, final),
                            ),
                            finalEntered = false,
                            paidSideBasis = PricingSideBasis.TOTAL,
                        )
                    } else {
                        working.copy(
                            amounts = working.amounts.copy(rate = ""),
                            pricingError = if (discount != null) BillPricingError.AMOUNT_OUT_OF_RANGE else null,
                        )
                    }
                }
                working.finalEntered -> {
                    val final = BillMoney.cents(working.amounts.final)
                    if (final != null && final <= original) {
                        val discount = original - final
                        working.copy(
                            amounts = working.amounts.copy(
                                discount = if (discount > 0L) BillMoney.input(discount) else "",
                                unitPrice = exactUnitText(final, qty),
                                rate = BillMoney.rateInput(original, final),
                            ),
                            discountEntered = false,
                        )
                    } else {
                        working.copy(
                            amounts = working.amounts.copy(
                                discount = "",
                                unitPrice = exactUnitText(final, qty),
                                rate = "",
                            ),
                            pricingError = if (final != null) BillPricingError.AMOUNT_OUT_OF_RANGE else null,
                        )
                    }
                }
                else -> working.copy(
                    amounts = working.amounts.copy(
                        discount = "",
                        unitPrice = "",
                        rate = "",
                    ),
                    finalEntered = false,
                    discountEntered = false,
                    paidSideBasis = PricingSideBasis.TOTAL,
                )
            }
        }
        val original = working.effectiveOriginalTotal
        val final = BillMoney.cents(working.amounts.final)
        return working.copy(
            amounts = working.amounts.copy(
                originalUnit = exactUnitText(original, qty),
                unitPrice = exactUnitText(final, qty),
            ),
        )
    }

    fun editFinalTotal(text: String): BillDraft = editAmount(AmountField.FINAL, text)
    val requiresAccount get() = type == BillType.STORED_VALUE_USE || type == BillType.EXPENSE && recharge
    val isTransport get() = type != BillType.INCOME && category == "transport"
    val isUtility get() = type != BillType.INCOME && category == "utility"
    val isGroupBuy get() = type == BillType.EXPENSE && category == "groupBuy"
    val valid get() = title.trim().isNotEmpty() && values() != null &&
        (!requiresAccount || accountId != null) && (!isGroupBuy || validUntil != null)

    fun withDefaultGroupBuyExpiry(now: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault()): BillDraft {
        if (!isGroupBuy || validUntil != null) return this
        return copy(validUntil = Instant.ofEpochMilli(now).atZone(zone).plusDays(7).toInstant().toEpochMilli())
    }

    fun withType(value: BillType): BillDraft {
        if (value == type) return this
        val total = (values()?.final ?: BillMoney.cents(amounts.final))?.takeIf { it > 0L }
        val qty = count
        val unitText = exactUnitText(total, qty)
        val totalText = total?.let(BillMoney::input).orEmpty()
        return copy(
            type = value,
            pricingMode = BillPricingMode.TOTAL_DISCOUNT,
            category = if ((value == BillType.INCOME) != (type == BillType.INCOME)) {
                if (value == BillType.INCOME) "salary" else "dining"
            } else category,
            amounts = AmountInput(
                original = if (value == BillType.EXPENSE) totalText else "",
                originalUnit = if (value == BillType.EXPENSE) unitText else "",
                final = totalText,
                unitPrice = unitText,
                discount = "",
                rate = "",
                last = AmountField.FINAL,
            ),
            sourcePricing = null,
            originalEntered = value == BillType.EXPENSE && totalText.isNotBlank(),
            discountEntered = false,
            finalEntered = totalText.isNotBlank(),
            originalSideBasis = PricingSideBasis.TOTAL,
            paidSideBasis = PricingSideBasis.TOTAL,
            quantityDerived = false,
            pricingError = null,
            lastPrice = if (value == BillType.EXPENSE && totalText.isNotBlank()) PriceSide.ORIGINAL else null,
            discountPending = false,
            discountPendingSide = null,
            recharge = value == BillType.EXPENSE && recharge,
            accountId = if (value == BillType.INCOME) null else accountId,
        )
    }

    companion object {
        private fun input(record: BillRecord): AmountInput {
            val qty = record.quantity.coerceAtLeast(1L)
            if (record.type != BillType.EXPENSE) {
                val exactUnit = (record.originalUnitPrice ?: record.unitPrice)
                    ?.takeIf { BillPricing.total(it, qty) == record.amounts.final }
                    ?: BillPricing.exactUnit(record.amounts.final, qty)
                return AmountInput(
                    final = BillMoney.input(record.amounts.final),
                    unitPrice = exactUnit?.let(BillMoney::input).orEmpty(),
                    last = AmountField.FINAL,
                    companionField = AmountField.FINAL,
                )
            }
            // 不再对旧账单执行截断反除；不能整除时保留空白单价并由界面提示约算单价。
            val exactOriginalUnit = record.originalUnitPrice
                ?.takeIf { BillPricing.total(it, qty) == record.amounts.original }
                ?: BillPricing.exactUnit(record.amounts.original, qty)
            val exactFinalUnit = record.unitPrice
                ?.takeIf { BillPricing.total(it, qty) == record.amounts.final }
                ?: BillPricing.exactUnit(record.amounts.final, qty)
            return AmountInput(
                original = BillMoney.input(record.amounts.original),
                originalUnit = exactOriginalUnit?.let(BillMoney::input).orEmpty(),
                final = BillMoney.input(record.amounts.final),
                unitPrice = exactFinalUnit?.let(BillMoney::input).orEmpty(),
                discount = if (record.amounts.discount > 0L) BillMoney.input(record.amounts.discount) else "",
                rate = BillMoney.rateInput(record.amounts.original, record.amounts.final),
                last = AmountField.FINAL,
                companionField = AmountField.FINAL,
            )
        }
        fun from(record: BillRecord, duplicate: Boolean = false, now: Long = System.currentTimeMillis()): BillDraft {
            val qty = record.quantity.coerceAtLeast(1L)
            val amounts = input(record)
            val originalByUnit = record.type == BillType.EXPENSE && qty > 1L &&
                record.originalUnitPrice != null && BillPricing.total(record.originalUnitPrice, qty) == record.amounts.original
            val paidByUnit = qty > 1L && when {
                record.type == BillType.EXPENSE -> record.pricingMode == BillPricingMode.UNIT_PRICE &&
                    record.unitPrice != null && BillPricing.total(record.unitPrice, qty) == record.amounts.final
                else -> (record.originalUnitPrice ?: record.unitPrice)
                    ?.let { BillPricing.total(it, qty) == record.amounts.final } == true
            }
            return BillDraft(
                id = if (duplicate) UUID.randomUUID().toString() else record.id,
                revision = if (duplicate) null else record.revision,
                title = record.title,
                amounts = amounts,
                type = record.type,
                quantity = record.quantity.toString(),
                pricingMode = record.pricingMode,
                sourcePricing = BillPricingSource(
                    record.quantity, record.type, amounts, record.amounts,
                    record.pricingMode, record.originalUnitPrice, record.unitPrice,
                ),
                originalEntered = record.type == BillType.EXPENSE,
                discountEntered = record.type == BillType.EXPENSE && record.amounts.discount > 0L && !paidByUnit,
                finalEntered = record.type != BillType.EXPENSE || paidByUnit || record.amounts.discount == 0L,
                originalSideBasis = if (originalByUnit) PricingSideBasis.UNIT else PricingSideBasis.TOTAL,
                paidSideBasis = if (paidByUnit) PricingSideBasis.UNIT else PricingSideBasis.TOTAL,
                lastPrice = if (record.type == BillType.EXPENSE) PriceSide.ORIGINAL else null,
                discountPending = false,
                discountPendingSide = null,
                category = record.category,
                payment = record.payment,
                occurredAt = if (duplicate) now else record.occurredAt,
                note = record.note.orEmpty(),
                start = record.startLocation.orEmpty(),
                end = record.endLocation.orEmpty(),
                lines = record.transportLines.orEmpty(),
                utilityNumber = record.utilityAccountNumber.orEmpty(),
                validUntil = record.validUntil,
                recharge = record.type == BillType.EXPENSE && record.accountId != null,
                accountId = record.accountId,
                imageAssetId = record.imageAssetId,
                imageSourceId = record.id,
                hasImage = record.hasImage,
                isDuplicate = duplicate,
            )
        }
    }
}

data class BillFilter(val type: BillType? = null, val category: String? = null, val incomeCategory: String? = null,
    val payment: PaymentMethod? = null, val query: String = "") : Serializable {
    fun withType(value: BillType?) = copy(type = value, category = if (value == BillType.INCOME) null else category,
        incomeCategory = if (value != BillType.INCOME) null else incomeCategory)
    fun matches(bill: BillRecord, searchable: String): Boolean = (type == null || type == bill.type) &&
        (category == null || bill.type != BillType.INCOME && category == bill.category) &&
        (incomeCategory == null || bill.type == BillType.INCOME && incomeCategory == bill.category) &&
        (payment == null || payment == bill.payment) && searchable.contains(query.trim(), ignoreCase = true)
}

data class BillSummary(val todayExpense: BigInteger, val todayIncome: BigInteger, val todayDiscount: BigInteger,
    val todayRecharge: BigInteger, val todayUse: BigInteger, val monthExpense: BigInteger,
    val monthIncome: BigInteger, val monthDiscount: BigInteger, val monthUse: BigInteger) {
    companion object {
        fun calculate(bills: List<BillRecord>, now: Long, zone: ZoneId): BillSummary {
            val date = Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
            val today = bills.filter { Instant.ofEpochMilli(it.occurredAt).atZone(zone).toLocalDate() == date }
            val month = bills.filter { val day = Instant.ofEpochMilli(it.occurredAt).atZone(zone).toLocalDate(); day.year == date.year && day.month == date.month }
            fun List<BillRecord>.sum(type: BillType, discount: Boolean = false) = filter { it.type == type }.fold(BigInteger.ZERO) { sum, bill ->
                sum + BigInteger.valueOf(if (discount) bill.countedDiscount(now) else bill.countedAmount(now))
            }
            return BillSummary(today.sum(BillType.EXPENSE), today.sum(BillType.INCOME), today.sum(BillType.EXPENSE, true),
                today.filter { it.accountId != null }.sum(BillType.EXPENSE), today.sum(BillType.STORED_VALUE_USE),
                month.sum(BillType.EXPENSE), month.sum(BillType.INCOME), month.sum(BillType.EXPENSE, true), month.sum(BillType.STORED_VALUE_USE))
        }
    }
}

class StaleBillException : IllegalStateException("Record changed; reload before saving")
class AccountInUseException : IllegalStateException("Account is referenced by live bills")
interface BillsRepository {
    val bills: Flow<List<BillRecord>>
    val accounts: Flow<List<StoredValueAccount>>
    suspend fun save(draft: BillDraft): String
    suspend fun delete(id: String, revision: String)
    suspend fun redeem(id: String, revision: String)
    suspend fun refund(id: String, revision: String, reason: String?)
    suspend fun saveAccount(id: String, revision: String?, name: String, kind: AccountKind, balance: Long, note: String?): String
    suspend fun deleteAccount(id: String, revision: String)
}
