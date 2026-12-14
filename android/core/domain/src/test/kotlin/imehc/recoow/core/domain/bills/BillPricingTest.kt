package imehc.recoow.core.domain.bills

import org.junit.Assert.*
import org.junit.Test

class BillPricingTest {
    private fun multiDraft() = BillDraft(title = "三件商品")
        .withQuantity("3")
        .editAmount(AmountField.ORIGINAL_UNIT, "20")

    @Test fun singleItemFastEntryAndTwoInputEquationWithoutAnchorTraps() {
        // 1. 单件直接填实付即可保存（原价默认同实付，优惠为 0）。
        val paidOnly = BillDraft(title = "咖啡").editFinalTotal("35")
        assertEquals(3500L, paidOnly.implicitOriginalPlaceholder)
        assertEquals(BillAmounts(3500, 0, 3500), paidOnly.values())
        assertEquals(BillPricingMode.TOTAL_DISCOUNT, paidOnly.savedPricingMode)
        assertEquals(3500L, paidOnly.savedOriginalUnit)
        assertNull(paidOnly.savedUnitPrice)

        // 2. 先填实付 35，再逐字补原价 "4" -> "40"：不清空数量、不丢实付，敲完即得优惠 5。
        val typingOriginal = paidOnly.editAmount(AmountField.ORIGINAL, "4")
        assertEquals(1L, typingOriginal.count)
        assertEquals("35", typingOriginal.amounts.final)
        assertEquals(BillPricingError.AMOUNT_OUT_OF_RANGE, typingOriginal.pricingError)
        assertNull(typingOriginal.values())
        val completed = typingOriginal.editAmount(AmountField.ORIGINAL, "40")
        assertNull(completed.pricingError)
        assertEquals("5.00", completed.amounts.discount)
        assertEquals(BillAmounts(4000, 500, 3500), completed.values())

        // 3. 已有原价 100 和实付 80（优惠 20），再改优惠 15 保持原价 100、重算实付 85，且退格改原价不劫持数量。
        val base = BillDraft(title = "午餐").editAmount(AmountField.ORIGINAL, "100").editFinalTotal("80")
        assertEquals("20.00", base.amounts.discount)
        val editedDiscount = base.editAmount(AmountField.DISCOUNT, "15")
        assertEquals("100", editedDiscount.amounts.original)
        assertEquals("85.00", editedDiscount.amounts.final)
        assertEquals(BillAmounts(10000, 1500, 8500), editedDiscount.values())
        val backspaced = base.editAmount(AmountField.ORIGINAL, "10").editAmount(AmountField.ORIGINAL, "120")
        assertEquals(1L, backspaced.count)
        assertEquals("80", backspaced.amounts.final)
        assertEquals("40.00", backspaced.amounts.discount)
        assertEquals(BillAmounts(12000, 4000, 8000), backspaced.values())

        // 4. 兼容程序直接构造未填 discount 的草稿（如 OverviewNavigationTest / BenchmarkFixtureActivity）。
        val fixture = BillDraft(title = "夹具", amounts = AmountInput(original = "12.00", final = "10.00"))
        assertEquals(BillAmounts(1200, 200, 1000), fixture.values())
    }

    @Test fun multiItemWholeBillCouponAndDiscountedUnitScaling() {
        // 按原单价 + 整单优惠：改数量保持原单价和整单优惠，重算实付合计。
        val coupon = multiDraft().editAmount(AmountField.DISCOUNT, "10")
        assertEquals(BillAmounts(6000, 1000, 5000), coupon.values())
        assertEquals(BillPricingMode.TOTAL_DISCOUNT, coupon.savedPricingMode)
        assertEquals(2000L, coupon.savedOriginalUnit)
        assertNull(coupon.savedUnitPrice)
        assertEquals(1667L, coupon.approxUnitPrice)
        val scaledCoupon = coupon.withQuantity("4")
        assertEquals(BillAmounts(8000, 1000, 7000), scaledCoupon.values())
        assertEquals("17.50", scaledCoupon.amounts.unitPrice)

        // 按折后单价：改数量保持折后单价，同步缩放实付合计，落库 pricingMode = UNIT_PRICE。
        val byUnit = multiDraft().editAmount(AmountField.UNIT_PRICE, "18")
        assertEquals(BillAmounts(6000, 600, 5400), byUnit.values())
        assertEquals(BillPricingMode.UNIT_PRICE, byUnit.savedPricingMode)
        assertEquals(1800L, byUnit.savedUnitPrice)
        val scaledUnit = byUnit.withQuantity("4")
        assertEquals(BillAmounts(8000, 800, 7200), scaledUnit.values())
        assertEquals(BillPricingMode.UNIT_PRICE, scaledUnit.savedPricingMode)
        assertEquals(BillAmounts(9000, 3600, 5400), byUnit.editAmount(AmountField.ORIGINAL_UNIT, "30").values())

        // 原单价为空时，多位数折后单价逐字输入（"2" -> "25"）不破坏已填优惠。
        val typingUnit = BillDraft(title = "逐字输入")
            .withQuantity("2")
            .editAmount(AmountField.DISCOUNT, "10")
            .editAmount(AmountField.UNIT_PRICE, "2")
            .editAmount(AmountField.UNIT_PRICE, "25")
        assertEquals("10", typingUnit.amounts.discount)
        assertEquals("60.00", typingUnit.amounts.original)
        assertEquals("30.00", typingUnit.amounts.originalUnit)
        assertEquals(BillAmounts(6000, 1000, 5000), typingUnit.values())

        // 原单价和优惠都为空时，只填折后单价也能直接保存。
        val unitOnly = BillDraft(title = "折后单价").withQuantity("3").editAmount(AmountField.UNIT_PRICE, "18")
        assertEquals(BillAmounts(5400, 0, 5400), unitOnly.values())
        assertEquals(BillPricingMode.UNIT_PRICE, unitOnly.savedPricingMode)
        assertEquals(1800L, unitOnly.savedUnitPrice)
    }

    @Test fun nonDivisibleBundlesAndExplicitReverseQuantityCalculation() {
        // 不可整除打包价（3 件共 ¥50）：直接保存，单价留空并给出约算参考，不报错。
        val bundle = BillDraft(title = "3杯奶茶").withQuantity("3").editFinalTotal("50")
        assertNull(bundle.pricingError)
        assertEquals("", bundle.amounts.originalUnit)
        assertEquals("", bundle.amounts.unitPrice)
        assertEquals(1667L, bundle.approxOriginalUnit)
        assertEquals(1667L, bundle.approxUnitPrice)
        assertEquals(BillAmounts(5000, 0, 5000), bundle.values())
        assertNull(bundle.savedOriginalUnit)
        assertNull(bundle.savedUnitPrice)

        // 3 件原价合计 ¥100、优惠 ¥10、实付 ¥90：原单价约 ¥33.33，折后单价精确 ¥30.00，直接保存。
        val totalEdited = BillDraft(title = "满减打包")
            .withQuantity("3")
            .editAmount(AmountField.ORIGINAL, "100")
            .editAmount(AmountField.DISCOUNT, "10")
        assertEquals(3333L, totalEdited.approxOriginalUnit)
        assertEquals("30.00", totalEdited.amounts.unitPrice)
        assertEquals(BillAmounts(10000, 1000, 9000), totalEdited.values())
        assertNull(totalEdited.savedOriginalUnit)

        // 先填实付 50 + 优惠 10，改数量 3 自动算出原单价 20（实付单价约 16.67，不报错）。
        val paidAndDiscount = BillDraft(title = "反算单价")
            .editFinalTotal("50")
            .editAmount(AmountField.DISCOUNT, "10")
            .withQuantity("3")
        assertEquals("60.00", paidAndDiscount.amounts.original)
        assertEquals("20.00", paidAndDiscount.amounts.originalUnit)
        assertEquals(1667L, paidAndDiscount.approxUnitPrice)
        assertEquals(BillAmounts(6000, 1000, 5000), paidAndDiscount.values())

        // 清空数量后输入多位数原单价（"2" -> "20"）或折后单价反算数量，不整除时提示但不清空总价。
        val clearedQty = paidAndDiscount.withQuantity("")
        val typingUnitForQty = clearedQty.editAmount(AmountField.ORIGINAL_UNIT, "2")
        assertEquals("30", typingUnitForQty.quantity)
        val solvedByOrig = typingUnitForQty.editAmount(AmountField.ORIGINAL_UNIT, "20")
        assertEquals("3", solvedByOrig.quantity)
        assertEquals(BillAmounts(6000, 1000, 5000), solvedByOrig.values())

        val badQty = clearedQty.editAmount(AmountField.ORIGINAL_UNIT, "25")
        assertEquals("", badQty.quantity)
        assertEquals("50", badQty.amounts.final)
        assertEquals("10", badQty.amounts.discount)
        assertEquals(BillPricingError.QUANTITY_NOT_DIVISIBLE, badQty.pricingError)
        assertNull(badQty.values())

        val solvedByPaidUnit = BillDraft(title = "折后单价反算数量")
            .editFinalTotal("54")
            .editAmount(AmountField.DISCOUNT, "6")
            .withQuantity("")
            .editAmount(AmountField.UNIT_PRICE, "18")
        assertEquals("3", solvedByPaidUnit.quantity)
        assertEquals("20.00", solvedByPaidUnit.amounts.originalUnit)
        assertEquals(BillAmounts(6000, 600, 5400), solvedByPaidUnit.values())
    }

    @Test fun discountRateIsOneShotCalculatorAndNeverDesyncsSavedTotals() {
        // 正向折扣向下截断，且后续改数量不会因 rate 残留导致所见非所存（回归 F1）。
        val rated = BillDraft(title = "折扣")
            .withQuantity("2")
            .editAmount(AmountField.ORIGINAL_UNIT, "50")
            .editAmount(AmountField.RATE, "8")
        assertEquals("80.00", rated.amounts.final)
        assertEquals("20.00", rated.amounts.discount)
        val afterQty = rated.withQuantity("3")
        assertEquals("130.00", afterQty.amounts.final)
        assertEquals("20.00", afterQty.amounts.discount)
        assertEquals(BillAmounts(15000, 2000, 13000), afterQty.values())

        // 反向折扣：仅填实付 80 + 8 折 -> 反算原价 100、优惠 20。
        val reverseRate = BillDraft(title = "反算折扣").editFinalTotal("80").editAmount(AmountField.RATE, "8")
        assertEquals("100.00", reverseRate.amounts.original)
        assertEquals("20.00", reverseRate.amounts.discount)
        assertEquals(BillAmounts(10000, 2000, 8000), reverseRate.values())

        // 清空折扣不报错也不清空实付；非法折扣标红且禁保存。
        val clearedRate = rated.editAmount(AmountField.RATE, "")
        assertFalse(clearedRate.rateInvalid)
        assertEquals(BillAmounts(10000, 2000, 8000), clearedRate.values())
        for (text in listOf("-1", "10.01", "88", "88%")) {
            val invalid = rated.editAmount(AmountField.RATE, text)
            assertTrue(text, invalid.rateInvalid)
            assertNull(text, invalid.values())
            assertFalse(text, invalid.valid)
        }
        val trunc = BillDraft(title = "截断").withQuantity("3").editAmount(AmountField.ORIGINAL_UNIT, "0.01").editAmount(AmountField.RATE, "9")
        assertEquals(BillAmounts(3, 1, 2), trunc.values())
    }

    @Test fun copyReopenLegacyRemaindersAndNonExpenseBillsStayConsistent() {
        // 不可整除旧账单重开不截断反除，保持空白单价与精确总价。
        val legacy = BillRecord("legacy", "v", "旧账单", BillAmounts(6001, 1101, 4900),
            BillType.EXPENSE, "shopping", PaymentMethod.CASH, 1, quantity = 3)
        val draft = BillDraft.from(legacy)
        assertEquals("", draft.amounts.originalUnit)
        assertEquals(2000L, draft.approxOriginalUnit)
        assertEquals(legacy.amounts, draft.copy(note = "只改备注").values())
        assertEquals(BillAmounts(6001, 1001, 5000), draft.editFinalTotal("50").values())
        assertNull(draft.editFinalTotal("50").savedOriginalUnit)

        // 单价账单重开保留按折后单价缩放能力。
        val unitRecord = BillRecord("unit", "v", "多件单价", BillAmounts(6000, 600, 5400),
            BillType.EXPENSE, "shopping", PaymentMethod.CASH, 1,
            quantity = 3, originalUnitPrice = 2000, unitPrice = 1800, pricingMode = BillPricingMode.UNIT_PRICE)
        val reopenedUnit = BillDraft.from(unitRecord)
        assertEquals("18.00", reopenedUnit.amounts.unitPrice)
        assertEquals(BillAmounts(8000, 800, 7200), reopenedUnit.withQuantity("4").values())
        assertEquals(BillPricingMode.UNIT_PRICE, reopenedUnit.savedPricingMode)

        // 非支出账单：单价写入 savedOriginalUnit，savedUnitPrice 恒为 null，且从支出切换继承实付（哪怕除不尽）。
        val use = BillDraft(title = "刷卡", type = BillType.STORED_VALUE_USE).withQuantity("3").editAmount(AmountField.UNIT_PRICE, "18")
        assertEquals(BillAmounts(5400, 0, 5400), use.values())
        assertEquals(1800L, use.savedOriginalUnit)
        assertNull(use.savedUnitPrice)
        val fromIndivisibleExpense = BillDraft(title = "转收入").withQuantity("3").editFinalTotal("50").withType(BillType.INCOME)
        assertEquals(BillAmounts(5000, 0, 5000), fromIndivisibleExpense.values())
        assertNull(fromIndivisibleExpense.savedOriginalUnit)
        assertNull(fromIndivisibleExpense.savedUnitPrice)
    }

    @Test fun copyRecalculatesEitherPriceWithFixedDiscount() {
        val record = BillRecord("source", "v", "复制支出", BillAmounts(10000, 2000, 8000),
            BillType.EXPENSE, "dining", PaymentMethod.CASH, 1)
        val duplicate = BillDraft.from(record, duplicate = true)
        assertEquals(record.amounts, duplicate.values())
        assertEquals("110.00", duplicate.editFinalTotal("90").amounts.original)
        assertEquals(BillAmounts(2000, 2000, 0), duplicate.editFinalTotal("0").values())

        val changedOriginal = duplicate.editAmount(AmountField.ORIGINAL, "").editAmount(AmountField.ORIGINAL, "120")
        assertEquals("100.00", changedOriginal.amounts.final)
        val changedPaid = changedOriginal.editFinalTotal("").editFinalTotal("130")
        assertEquals("150.00", changedPaid.amounts.original)
        assertEquals(BillAmounts(15000, 2000, 13000), changedPaid.values())
        assertEquals(BillAmounts(18000, 1000, 17000), changedPaid.editAmount(AmountField.DISCOUNT, "10")
            .editAmount(AmountField.ORIGINAL, "180").values())
        assertNull(duplicate.editAmount(AmountField.ORIGINAL, "19").values())

        val unitRecord = record.copy(quantity = 2, pricingMode = BillPricingMode.UNIT_PRICE,
            originalUnitPrice = 5000, unitPrice = 4000)
        val unitCopy = BillDraft.from(unitRecord, duplicate = true)
        assertEquals("50.00", unitCopy.editAmount(AmountField.ORIGINAL_UNIT, "60").amounts.unitPrice)
        val changedUnit = unitCopy.editAmount(AmountField.UNIT_PRICE, "45")
        assertEquals("55.00", changedUnit.amounts.originalUnit)
        assertEquals(BillAmounts(11000, 2000, 9000), changedUnit.values())

        val noDiscount = BillDraft.from(record.copy(amounts = BillAmounts(10000, 0, 10000)), duplicate = true)
        assertEquals("110.00", noDiscount.editFinalTotal("110").amounts.original)
        assertEquals(BillAmounts(9000, 0, 9000), noDiscount.editAmount(AmountField.ORIGINAL, "90").values())
    }

    @Test fun rejectsInvalidInputsAndOverflow() {
        for (text in listOf("", "0", "-1", "1.5", "1e2", "9223372036854775808")) assertNull(BillPricing.quantity(text))
        assertNull(BillPricing.total(Long.MAX_VALUE, 2))
        assertEquals(Long.MAX_VALUE, BillPricing.total(Long.MAX_VALUE, 1))
        assertNull(multiDraft().editFinalTotal("60.01").values())
        assertNull(multiDraft().editAmount(AmountField.DISCOUNT, "60.01").values())
        assertNull(multiDraft().editAmount(AmountField.ORIGINAL_UNIT, "92233720368547758.07").values())
        assertNull(multiDraft().editAmount(AmountField.ORIGINAL_UNIT, ".").values())
        assertNull(multiDraft().editAmount(AmountField.UNIT_PRICE, "1.2.3").values())
        assertNull(multiDraft().withQuantity("0").values())
        assertEquals(0L, multiDraft().editFinalTotal("0").values()!!.final)

        // 清空原价会连带清理自动推导的实付或优惠，避免幽灵保存或卡死草稿（回归 F2）。
        val clearedOriginal = BillDraft(title = "清空原价").editAmount(AmountField.ORIGINAL, "100").editAmount(AmountField.ORIGINAL, "")
        assertEquals("", clearedOriginal.amounts.final)
        assertNull(clearedOriginal.values())
        val clearedAfterPaid = BillDraft(title = "清空原价保实付").editAmount(AmountField.ORIGINAL, "100").editFinalTotal("80").editAmount(AmountField.ORIGINAL, "")
        assertEquals("", clearedAfterPaid.amounts.discount)
        assertEquals(BillAmounts(8000, 0, 8000), clearedAfterPaid.values())

        // 仅填折后单价时改数量不产出过时原单价；反向折扣后改数量同步重算原价（回归 F3）。
        val unitOnlyRescaled = BillDraft(title = "单价改量").withQuantity("3").editAmount(AmountField.UNIT_PRICE, "20").withQuantity("2")
        assertEquals("", unitOnlyRescaled.amounts.originalUnit)
        assertEquals("40.00", unitOnlyRescaled.amounts.final)
        val reverseRateRescaled = BillDraft(title = "反折扣改量").withQuantity("2").editAmount(AmountField.UNIT_PRICE, "40").editAmount(AmountField.RATE, "8").withQuantity("3")
        assertEquals("120.00", reverseRateRescaled.amounts.final)
        assertEquals("150.00", reverseRateRescaled.amounts.original)
        assertEquals(BillAmounts(15000, 3000, 12000), reverseRateRescaled.values())

        // 反算数量后编辑其他金额字段即退出反算数量态，不再清空数量（回归 F4）。
        val afterSolve = BillDraft(title = "反算后改价").editFinalTotal("60").withQuantity("").editAmount(AmountField.UNIT_PRICE, "20")
            .editFinalTotal("50").editAmount(AmountField.UNIT_PRICE, "18")
        assertEquals("3", afterSolve.quantity)
        assertEquals("54.00", afterSolve.amounts.final)

        // 0 元实付支出切换为收入时清空无效 0.00（回归 F6）。
        val zeroToIncome = BillDraft(title = "零元切收入").editAmount(AmountField.ORIGINAL, "100").editFinalTotal("0").withType(BillType.INCOME)
        assertEquals("", zeroToIncome.amounts.final)
        assertNull(zeroToIncome.values())
    }
}
