package imehc.recoow.core.domain.bills

import org.junit.Assert.*
import org.junit.Test

class BillPricingTest {
    private fun draft() = BillDraft(title = "三件商品").editAmount(AmountField.ORIGINAL, "20").withQuantity("3")

    @Test fun wholeBillDiscountIsDefaultAndAmountEditsNeverChangeQuantity() {
        val initial = draft()
        assertEquals(BillPricingMode.TOTAL_DISCOUNT, initial.pricingMode)
        assertEquals(1L, BillDraft().count)
        val discounted = initial.editAmount(AmountField.DISCOUNT, "10")
        assertEquals(BillAmounts(6000, 1000, 5000), discounted.values())
        val paid = discounted.editAmount(AmountField.FINAL, "49")
        assertEquals("11.00", paid.amounts.discount)
        assertEquals(3L, paid.count)
        assertEquals(BillAmounts(9000, 1100, 7900), paid.editAmount(AmountField.ORIGINAL, "30").values())
        assertEquals(BillAmounts(8000, 1100, 6900), paid.withQuantity("4").values())
        assertEquals(BillAmounts(9000, 1100, 7900), paid.editAmount(AmountField.ORIGINAL, "").editAmount(AmountField.ORIGINAL, "30").values())
        assertEquals(BillAmounts(8000, 1100, 6900), paid.withQuantity("").withQuantity("4").values())
        val rate = initial.editAmount(AmountField.ORIGINAL, "0.01").editAmount(AmountField.RATE, "9")
        assertEquals(BillAmounts(3, 1, 2), rate.values())
    }

    @Test fun unitPriceModeAndDirectTotalEditingUseExactCents() {
        val unit = draft().withPricingMode(BillPricingMode.UNIT_PRICE).editAmount(AmountField.FINAL, "18")
        assertEquals(BillAmounts(6000, 600, 5400), unit.values())
        assertEquals(BillAmounts(8000, 800, 7200), unit.withQuantity("4").values())
        assertEquals(BillAmounts(9000, 3600, 5400), unit.editAmount(AmountField.ORIGINAL, "30").values())
        val paid = unit.editFinalTotal("50")
        assertEquals(BillPricingMode.TOTAL_DISCOUNT, paid.pricingMode)
        assertEquals(BillAmounts(6000, 1000, 5000), paid.values())
        assertEquals(3L, paid.count)
        assertNull(paid.withPricingMode(BillPricingMode.UNIT_PRICE).values())
        assertEquals(BillAmounts(6000, 600, 5400), unit.withPricingMode(BillPricingMode.TOTAL_DISCOUNT).values())
    }

    @Test fun discountRateUsesZeroToTenInBothPricingModes() {
        for (mode in BillPricingMode.entries) {
            val initial = draft().withPricingMode(mode).editAmount(AmountField.RATE, "8.8")
            assertEquals(BillAmounts(6000, 720, 5280), initial.values())
            assertEquals(BillAmounts(6000, 6000, 0), initial.editAmount(AmountField.RATE, "0").values())
            assertEquals(BillAmounts(6000, 0, 6000), initial.editAmount(AmountField.RATE, "10").values())
            for (text in listOf("", "-1", "10.01", "88", "88%")) {
                val invalid = initial.editAmount(AmountField.RATE, text)
                assertNull(invalid.values())
                assertFalse(invalid.valid)
                assertEquals("", invalid.amounts.final)
                assertEquals(BillAmounts(6000, 720, 5280), invalid.editAmount(AmountField.RATE, "8.8").values())
            }
        }
    }

    @Test fun copyAndReopenPreserveModeAndExactTotal() {
        val record = BillRecord("bill", "v", "三件商品", BillAmounts(6000, 1100, 4900),
            BillType.EXPENSE, "shopping", PaymentMethod.CASH, 1,
            quantity = 3, originalUnitPrice = 2000)
        for (duplicate in listOf(false, true)) {
            val draft = BillDraft.from(record, duplicate)
            assertEquals("49.00", draft.amounts.final)
            assertEquals(record.amounts, draft.copy(note = "仅修改备注").values())
            assertEquals(BillAmounts(6000, 900, 5100), draft.editAmount(AmountField.FINAL, "51").values())
        }
        val unit = record.copy(amounts = BillAmounts(6000, 600, 5400), unitPrice = 1800, pricingMode = BillPricingMode.UNIT_PRICE)
        assertEquals("18.00", BillDraft.from(unit).amounts.final)
        assertEquals(BillPricingMode.UNIT_PRICE, BillDraft.from(unit, true).pricingMode)
        assertEquals(4900L, record.countedAmount(1))
        assertEquals(6000L, record.copy(accountId = "card").balanceDelta(1))
    }

    @Test fun rejectsInvalidInputsWithoutSavingStaleTotals() {
        for (text in listOf("", "0", "-1", "1.5", "1e2", "9223372036854775808")) assertNull(BillPricing.quantity(text))
        assertNull(BillPricing.total(Long.MAX_VALUE, 2))
        assertEquals(Long.MAX_VALUE, BillPricing.total(Long.MAX_VALUE, 1))
        assertNull(draft().editAmount(AmountField.FINAL, "60.01").values())
        assertNull(draft().editAmount(AmountField.DISCOUNT, "60.01").values())
        assertNull(draft().editAmount(AmountField.ORIGINAL, "92233720368547758.07").values())
        assertNull(draft().withQuantity("0").values())
        assertEquals(0L, draft().editAmount(AmountField.FINAL, "0").values()!!.final)
        val use = BillDraft(type = BillType.STORED_VALUE_USE).editAmount(AmountField.FINAL, "18").withQuantity("3")
        assertEquals(BillAmounts(5400, 0, 5400), use.values())
        val expense = use.withType(BillType.EXPENSE)
        assertEquals(BillAmounts(5400, 0, 5400), expense.values())
        assertEquals(BillAmounts(5400, 0, 5400), expense.withType(BillType.INCOME).values())
        assertNull(draft().editFinalTotal("50").withType(BillType.INCOME).values())
    }

    @Test fun legacyRemaindersSurviveNonPricingAndDiscountEdits() {
        val record = BillRecord("legacy", "v", "旧账单", BillAmounts(6001, 1101, 4900),
            BillType.EXPENSE, "shopping", PaymentMethod.CASH, 1, quantity = 3)
        val draft = BillDraft.from(record).copy(note = "只改备注")
        assertEquals(record.amounts, draft.values())
        assertTrue(draft.keepsSourcePricing)
        assertEquals(BillAmounts(6001, 1001, 5000), draft.editAmount(AmountField.FINAL, "50").values())
        assertNull(draft.sourcePricing!!.unitPrice)
        assertFalse(draft.withQuantity("4").keepsSourcePricing)
    }
}
