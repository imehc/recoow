import GRDB
import XCTest
@testable import recoow

@MainActor
final class BillQuantityTests: XCTestCase {
    func testLegacyPendingBillAddsDefaultsWithoutChangingTotalsOrFrozenRequests() throws {
        let database = try AppDatabase.makeInMemory()
        let bills = BillRepository(database: database, changeLogRepository: ChangeLogRepository(database: database), deviceIdentifier: DeviceIdentifier())
        let saved = try bills.saveBill(.makeNew(title: "旧账单", originalAmountCents: 2000, discountAmountCents: 123,
            finalAmountCents: 1877, billType: .expense, categoryRawValue: "shopping", paymentMethod: .cash,
            note: nil, startLocation: nil, endLocation: nil, transportLines: nil, occurredAt: 1, imageData: nil, deviceID: "test"))
        let sync = FullSyncRepository(database: database)
        let target = try sync.prepareTarget(connectionID: "test", capabilities: CloudCapabilities(protocolVersion: 2, accountId: "test",
            dataset: CloudDataset(generation: "generation", head: 0, minCursor: 0), contracts: SyncEntityCatalog.contracts, features: []))
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        for key in ["quantity", "pricing_mode", "original_unit_price_cents", "unit_price_cents"] { legacy.removeValue(forKey: key) }
        try database.writer.write { db in
            try db.execute(sql: "UPDATE sync_outbox SET payload_json = ?", arguments: [try FullSyncRepository.json(legacy)])
        }
        let pending = try XCTUnwrap(sync.pending(scope: target.scope).first)
        XCTAssertEqual(pending.item.snapshot["quantity"] as? Int, 1)
        XCTAssertEqual(pending.item.snapshot["pricing_mode"] as? String, "totalDiscount")
        XCTAssertEqual((pending.item.snapshot["final_amount_cents"] as? NSNumber)?.int64Value, 1877)
        XCTAssertNoThrow(try SyncEntityCatalog.entity("bills").upgrade(pending.item.snapshot, from: pending.item.dataVersion))
        var frozen = RecoowAPIClient.object(for: pending.item)
        frozen["snapshot"] = legacy
        frozen["dataVersion"] = 3
        let frozenJSON = try FullSyncRepository.json(frozen)
        try database.writer.write { db in
            try db.execute(sql: "UPDATE sync_outbox SET prepared_json = ?", arguments: [frozenJSON])
        }
        let retry = try XCTUnwrap(sync.pending(scope: target.scope).first)
        XCTAssertEqual(retry.item.dataVersion, 3)
        XCTAssertNil(retry.item.snapshot["pricing_mode"])
        XCTAssertEqual(try database.reader.read { try String.fetchOne($0, sql: "SELECT prepared_json FROM sync_outbox LIMIT 1") }, frozenJSON)
    }

    func testEarlyQuantitySchemaRepairsMissingPricingModeWithoutChangingBills() async throws {
        let database = try AppDatabase.makeInMemory()
        let changes = ChangeLogRepository(database: database)
        let repository = BillRepository(database: database, changeLogRepository: changes, deviceIdentifier: DeviceIdentifier())
        var bill = BillRecord.makeNew(title: "旧账单", originalAmountCents: 6000, discountAmountCents: 1100,
            finalAmountCents: 4900, billType: .expense, categoryRawValue: "shopping", paymentMethod: .cash,
            note: nil, startLocation: nil, endLocation: nil, transportLines: nil, occurredAt: 1,
            imageData: nil, deviceID: "test")
        bill.quantity = 3
        bill.originalUnitPriceCents = 2000
        let saved = try repository.saveBill(bill)
        let pendingBefore = try changes.fetchPending().map(\.payloadJSON)
        try await database.writer.write { db in
            try db.execute(sql: "ALTER TABLE bills DROP COLUMN pricing_mode")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v39_bill_pricing_mode'")
        }
        XCTAssertThrowsError(try repository.fetchRecentBills())
        try database.migrate()
        XCTAssertEqual(try repository.fetchRecentBills(), [saved])
        XCTAssertEqual(try repository.fetchBill(id: bill.id), saved)
        var observation = repository.observeBills().makeAsyncIterator()
        let initial = await observation.next()
        XCTAssertEqual(try XCTUnwrap(initial).get(), [saved])
        XCTAssertEqual(try changes.fetchPending().map(\.payloadJSON), pendingBefore)
        var edited = try XCTUnwrap(repository.fetchBill(id: bill.id))
        edited.note = "升级后继续编辑"
        let updated = try repository.saveBill(edited)
        XCTAssertEqual(updated.finalAmountCents, 4900)
        XCTAssertEqual(updated.quantity, 3)
        XCTAssertEqual(updated.pricingMode, "totalDiscount")
    }

    func testPricingModeRepairPreservesExistingUnitPriceMode() throws {
        let queue = try DatabaseQueue()
        try AppMigrator.makeMigrator().migrate(queue, upTo: "v38_bill_quantity")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO bills (id,created_at,updated_at,device_id,title,original_amount_cents,
                    discount_amount_cents,final_amount_cents,category,payment_method,occurred_at,
                    quantity,pricing_mode,original_unit_price_cents,unit_price_cents)
                VALUES ('unit',1,2,'test','单价账单',6000,600,5400,'shopping','cash',1,3,'unitPrice',2000,1800)
                """)
        }
        let before = try queue.read { try BillRecord.fetchAll($0) }
        try AppMigrator.migrate(queue)
        XCTAssertEqual(try queue.read { try BillRecord.fetchAll($0) }, before)
    }

    func testDiscountRateAcceptsOnlyZeroThroughTen() throws {
        for (input, expected) in [("0", "0"), ("10", "1"), ("10.00", "1"), ("8.8", "0.88"), ("8.8折", "0.88"), (".5", "0.05"), (" 8.8 ", "0.88")] {
            XCTAssertEqual(BillPricing.discountRateFraction(input), Decimal(string: expected), input)
        }
        for input in ["", "-1", "-0.1", "10.01", "88", "100", "88%", "8.8%", "1e1", "8abc", "1,0", "10.000000000000000000000000000000000000001"] {
            XCTAssertNil(BillPricing.discountRateFraction(input), input)
        }
        let rate = try XCTUnwrap(BillPricing.discountRateFraction("8.8"))
        let total = NSDecimalNumber(decimal: Decimal(6000) * rate).int64Value
        let unit = NSDecimalNumber(decimal: Decimal(2000) * rate).int64Value
        for mode in BillPricingMode.allCases {
            let amounts = try XCTUnwrap(BillPricing.amounts(originalUnit: 2000, quantity: 3, mode: mode,
                                                          discount: 6000 - total, unit: unit))
            XCTAssertEqual(amounts.final, 5280)
            XCTAssertEqual(amounts.discount, 720)
        }
    }

    func testBothPricingModesKeepExactTotals() throws {
        let total = try XCTUnwrap(BillPricing.amounts(originalUnit: 2000, quantity: 3, mode: .totalDiscount, discount: 1000))
        XCTAssertEqual(total.original, 6000)
        XCTAssertEqual(total.discount, 1000)
        XCTAssertEqual(total.final, 5000)
        let unit = try XCTUnwrap(BillPricing.amounts(originalUnit: 2000, quantity: 3, mode: .unitPrice, unit: 1800))
        XCTAssertEqual(unit.discount, 600)
        XCTAssertEqual(unit.final, 5400)
        XCTAssertNil(BillPricing.exactUnit(total: 5000, quantity: 3))
        XCTAssertEqual(BillPricing.exactUnit(total: 5400, quantity: 3), 1800)
        XCTAssertEqual(BillPricing.amounts(originalUnit: 3000, quantity: 3, mode: .totalDiscount, discount: 1000)?.final, 8000)
        XCTAssertEqual(BillPricing.amounts(originalUnit: 3000, quantity: 3, mode: .unitPrice, unit: 1800)?.final, 5400)
        XCTAssertNil(BillPricing.amounts(originalUnit: 2000, quantity: 3, mode: .totalDiscount, discount: 6001))
        XCTAssertNil(BillPricing.amounts(originalUnit: 2000, quantity: 3, mode: .unitPrice, unit: 2001))
        XCTAssertNil(BillPricing.total(unit: .max, quantity: 2))
        XCTAssertEqual(BillPricing.total(unit: .max, quantity: 1), .max)
        for text in ["", "0", "-1", "1.5", "1e2", "9223372036854775808"] { XCTAssertNil(BillPricing.quantity(text)) }
    }

    func testPricingDraftUnifiedTotalFirstAndReverseCalculation() throws {
        // 1. 单件直接填实付即可保存；先填实付再补原价不清空数量。
        let paidOnly = BillPricingDraft().editingFinalTotal("35")
        XCTAssertEqual(paidOnly.implicitOriginalPlaceholderCents, 3500)
        XCTAssertEqual(paidOnly.normalizedAmounts?.original, 3500)
        XCTAssertEqual(paidOnly.normalizedAmounts?.discount, 0)
        XCTAssertEqual(paidOnly.normalizedAmounts?.final, 3500)
        let typingOrig = paidOnly.editingOriginalTotal("4")
        XCTAssertEqual(typingOrig.quantity, 1)
        XCTAssertEqual(typingOrig.finalTotalText, "35")
        XCTAssertEqual(typingOrig.error, .amountOutOfRange)
        XCTAssertNil(typingOrig.normalizedAmounts)
        let completed = typingOrig.editingOriginalTotal("40")
        XCTAssertNil(completed.error)
        XCTAssertEqual(completed.discountText, "5.00")
        XCTAssertEqual(completed.normalizedAmounts?.final, 3500)

        // 2. 已有原价和实付时，改优惠保持原价、退格改原价不劫持数量。
        // 最近输入的是实付，再改优惠保留实付并重算原价。
        let base = BillPricingDraft().editingOriginalTotal("100").editingFinalTotal("80")
        let editedDisc = base.editingDiscount("15")
        XCTAssertEqual(editedDisc.originalTotalText, "95.00")
        XCTAssertEqual(editedDisc.finalTotalText, "80")
        let backspaced = base.editingOriginalTotal("10").editingOriginalTotal("120")
        XCTAssertEqual(backspaced.quantity, 1)
        XCTAssertEqual(backspaced.discountText, "40.00")

        // 3. 多件按原单价 + 整单优惠，以及按折后单价缩放。
        let multi = BillPricingDraft().editingQuantity("3").editingOriginalUnit("20")
        let coupon = multi.editingDiscount("10")
        XCTAssertEqual(coupon.normalizedAmounts?.final, 5000)
        XCTAssertEqual(coupon.savedPricingMode, .totalDiscount)
        XCTAssertEqual(coupon.approxUnitPriceCents, 1667)
        XCTAssertEqual(coupon.editingQuantity("4").normalizedAmounts?.final, 7000)

        let byUnit = multi.editingUnitPrice("18")
        XCTAssertEqual(byUnit.normalizedAmounts?.final, 5400)
        XCTAssertEqual(byUnit.savedPricingMode, .unitPrice)
        XCTAssertEqual(byUnit.savedUnitPriceCents, 1800)
        XCTAssertEqual(byUnit.editingQuantity("4").normalizedAmounts?.final, 7200)

        // 原单价为空时，多位数折后单价逐字输入（"2" -> "25"）不破坏已填优惠。
        let typingUnit = BillPricingDraft()
            .editingQuantity("2")
            .editingDiscount("10")
            .editingUnitPrice("2")
            .editingUnitPrice("25")
        XCTAssertEqual(typingUnit.discountText, "10")
        XCTAssertEqual(typingUnit.originalTotalText, "60.00")
        XCTAssertEqual(typingUnit.originalUnitText, "30.00")

        // 4. 不可整除打包价（3 件共 ¥50）直接保存，展示约算单价。
        let bundle = BillPricingDraft().editingQuantity("3").editingFinalTotal("50")
        XCTAssertNil(bundle.error)
        XCTAssertEqual(bundle.approxOriginalUnitCents, 1667)
        XCTAssertEqual(bundle.approxUnitPriceCents, 1667)
        XCTAssertEqual(bundle.normalizedAmounts?.final, 5000)
        XCTAssertNil(bundle.savedOriginalUnitPriceCents)
        XCTAssertNil(bundle.savedUnitPriceCents)

        // 5. 实付 + 优惠改数量反算单价；清空数量后输入多位数单价反算数量。
        let paidDisc = BillPricingDraft().editingFinalTotal("50").editingDiscount("10").editingQuantity("3")
        XCTAssertEqual(paidDisc.originalUnitText, "20.00")
        XCTAssertEqual(paidDisc.approxUnitPriceCents, 1667)
        let solvedByOrig = paidDisc.editingQuantity("").editingOriginalUnit("2").editingOriginalUnit("20")
        XCTAssertEqual(solvedByOrig.quantityText, "3")
        let badQty = paidDisc.editingQuantity("").editingOriginalUnit("25")
        XCTAssertEqual(badQty.quantityText, "")
        XCTAssertEqual(badQty.finalTotalText, "50")
        XCTAssertEqual(badQty.error, .quantityNotDivisible)
        XCTAssertNil(badQty.normalizedAmounts)

        let solvedByPaidUnit = BillPricingDraft()
            .editingFinalTotal("54")
            .editingDiscount("6")
            .editingQuantity("")
            .editingUnitPrice("18")
        XCTAssertEqual(solvedByPaidUnit.quantityText, "3")
        XCTAssertEqual(solvedByPaidUnit.originalUnitText, "20.00")

        // 6. 折扣作为一次性计算器（正向截断 + 仅填实付反算原价），改数量不因 rate 残留存错数。
        let rated = BillPricingDraft().editingQuantity("2").editingOriginalUnit("50").editingRate("8")
        let afterQty = rated.editingQuantity("3")
        XCTAssertEqual(afterQty.finalTotalText, "130.00")
        XCTAssertEqual(afterQty.normalizedAmounts?.final, 13000)
        let reverseRate = BillPricingDraft().editingFinalTotal("80").editingRate("8")
        XCTAssertEqual(reverseRate.originalTotalText, "100.00")
        XCTAssertEqual(reverseRate.discountText, "20.00")
        let clearedRate = rated.editingRate("")
        XCTAssertFalse(clearedRate.isRateInvalid)
        XCTAssertEqual(clearedRate.normalizedAmounts?.final, 8000)

        // 7. 不可整除旧收入账单往返改数量保持精确总价，且非支出不写 unitPriceCents。
        var legacyIncome = BillRecord.makeNew(title: "旧收入", originalAmountCents: 1000, discountAmountCents: 0,
            finalAmountCents: 1000, billType: .income, categoryRawValue: "salary", paymentMethod: .cash,
            note: nil, startLocation: nil, endLocation: nil, transportLines: nil, occurredAt: 1, imageData: nil, deviceID: "test")
        legacyIncome.quantity = 3
        let roundTrip = BillPricingDraft(bill: legacyIncome).editingQuantity("4").editingQuantity("3")
        XCTAssertEqual(roundTrip.normalizedAmounts?.final, 1000)
        XCTAssertNil(roundTrip.savedUnitPriceCents)

        // 8. 异常单价不静默保存、清空原价清理派生项、反算数量后编辑其他字段退出反算态、0 元切收入清空。
        XCTAssertNil(multi.editingOriginalUnit(".").normalizedAmounts)
        XCTAssertNil(multi.editingUnitPrice("1.2.3").normalizedAmounts)
        let clearedOrig = BillPricingDraft().editingOriginalTotal("100").editingOriginalTotal("")
        XCTAssertEqual(clearedOrig.finalTotalText, "")
        XCTAssertNil(clearedOrig.normalizedAmounts)
        let clearedWithPaid = BillPricingDraft().editingOriginalTotal("100").editingFinalTotal("80").editingOriginalTotal("")
        XCTAssertEqual(clearedWithPaid.discountText, "")
        XCTAssertEqual(clearedWithPaid.normalizedAmounts?.final, 8000)
        let unitRescaled = BillPricingDraft().editingQuantity("3").editingUnitPrice("20").editingQuantity("2")
        XCTAssertEqual(unitRescaled.originalUnitText, "")
        XCTAssertEqual(unitRescaled.finalTotalText, "40.00")
        let revRateRescaled = BillPricingDraft().editingQuantity("2").editingUnitPrice("40").editingRate("8").editingQuantity("3")
        XCTAssertEqual(revRateRescaled.finalTotalText, "120.00")
        XCTAssertEqual(revRateRescaled.originalTotalText, "150.00")
        let afterSolve = BillPricingDraft().editingFinalTotal("60").editingQuantity("").editingUnitPrice("20")
            .editingFinalTotal("50").editingUnitPrice("18")
        XCTAssertEqual(afterSolve.quantityText, "3")
        XCTAssertEqual(afterSolve.finalTotalText, "54.00")
        let zeroToIncome = BillPricingDraft().editingOriginalTotal("100").editingFinalTotal("0").changingBillType(.income)
        XCTAssertEqual(zeroToIncome.finalTotalText, "")
        XCTAssertNil(zeroToIncome.normalizedAmounts)
    }

    func testDiscountLowestPriorityRecencyPlaceholdersAndQuantityTotals() throws {
        // 只填原价：实付留空显示占位，不自动镜像；保存默认同原价。
        let originalOnly = BillPricingDraft().editingOriginalTotal("100")
        XCTAssertEqual(originalOnly.finalTotalText, "")
        XCTAssertEqual(originalOnly.implicitFinalPlaceholderCents, 10000)
        XCTAssertEqual(originalOnly.normalizedAmounts?.original, 10000)
        XCTAssertEqual(originalOnly.normalizedAmounts?.discount, 0)
        XCTAssertEqual(originalOnly.normalizedAmounts?.final, 10000)

        // 填原价和实付后自动算优惠。
        let both = originalOnly.editingFinalTotal("80")
        XCTAssertEqual(both.discountText, "20.00")

        // 优惠优先级最低：改优惠保留最近输入的一侧，重算更久未输入的一侧。
        let recentPaid = BillPricingDraft().editingFinalTotal("70").editingDiscount("10")
        XCTAssertEqual(recentPaid.finalTotalText, "70")
        XCTAssertEqual(recentPaid.originalTotalText, "80.00")
        let recentOriginal = BillPricingDraft().editingOriginalTotal("90").editingDiscount("10")
        XCTAssertEqual(recentOriginal.originalTotalText, "90")
        XCTAssertEqual(recentOriginal.finalTotalText, "80.00")

        // 清空优惠视为 0，保留最近输入的一侧并同步另一侧。
        let clearedDiscount = BillPricingDraft().editingFinalTotal("80")
            .editingOriginalTotal("100").editingDiscount("")
        XCTAssertEqual(clearedDiscount.originalTotalText, "100")
        XCTAssertEqual(clearedDiscount.finalTotalText, "100.00")

        // 清空实付/原价：保留另一侧、清空优惠；占位与保存默认同另一侧。
        let clearedPaid = both.editingFinalTotal("")
        XCTAssertEqual(clearedPaid.originalTotalText, "100")
        XCTAssertEqual(clearedPaid.discountText, "")
        XCTAssertEqual(clearedPaid.normalizedAmounts?.original, 10000)
        XCTAssertEqual(clearedPaid.normalizedAmounts?.discount, 0)
        XCTAssertEqual(clearedPaid.normalizedAmounts?.final, 10000)
        let clearedOriginal = both.editingOriginalTotal("")
        XCTAssertEqual(clearedOriginal.finalTotalText, "80")
        XCTAssertEqual(clearedOriginal.discountText, "")
        XCTAssertEqual(clearedOriginal.normalizedAmounts?.original, 8000)
        XCTAssertEqual(clearedOriginal.normalizedAmounts?.discount, 0)
        XCTAssertEqual(clearedOriginal.normalizedAmounts?.final, 8000)

        // 两个价格都为空时优惠先待定，填任一侧价格后再联动。
        let pending = BillPricingDraft().editingDiscount("15")
        XCTAssertEqual(pending.originalTotalText, "")
        XCTAssertEqual(pending.finalTotalText, "")
        XCTAssertEqual(pending.editingOriginalTotal("100").finalTotalText, "85.00")

        // 一件填好原价和实付后改数量：实付不变，原价和优惠保持不变，仅刷新单价。
        let quantityChanged = BillPricingDraft().editingOriginalTotal("100")
            .editingFinalTotal("80").editingQuantity("3")
        XCTAssertEqual(quantityChanged.originalTotalText, "100")
        XCTAssertEqual(quantityChanged.finalTotalText, "80")
        XCTAssertEqual(quantityChanged.discountText, "20.00")
        XCTAssertEqual(quantityChanged.normalizedAmounts?.original, 10000)
        XCTAssertEqual(quantityChanged.normalizedAmounts?.final, 8000)
    }

    func testCopyRecalculatesEitherPriceWithFixedDiscount() {
        var bill = BillRecord.makeNew(title: "复制支出", originalAmountCents: 10000, discountAmountCents: 2000,
            finalAmountCents: 8000, billType: .expense, categoryRawValue: "dining", paymentMethod: .cash,
            note: nil, startLocation: nil, endLocation: nil, transportLines: nil, occurredAt: 1, imageData: nil, deviceID: "test")
        let copy = BillPricingDraft(bill: bill, isDuplicate: true)
        XCTAssertTrue(copy.keepsSourcePricing)
        XCTAssertEqual(copy.editingFinalTotal("90").originalTotalText, "110.00")
        XCTAssertEqual(copy.editingFinalTotal("0").normalizedAmounts?.original, 2000)

        // 清空实付后原价保留、优惠清空；再填实付按普通规则重算优惠，不再改原价。
        let clearedFinal = copy.editingFinalTotal("")
        XCTAssertEqual(clearedFinal.originalTotalText, "100.00")
        XCTAssertEqual(clearedFinal.finalTotalText, "")
        XCTAssertEqual(clearedFinal.discountText, "")
        XCTAssertEqual(clearedFinal.normalizedAmounts?.original, 10000)
        XCTAssertEqual(clearedFinal.normalizedAmounts?.discount, 0)
        XCTAssertEqual(clearedFinal.normalizedAmounts?.final, 10000)
        let refilledFinal = clearedFinal.editingFinalTotal("90")
        XCTAssertEqual(refilledFinal.originalTotalText, "100.00")
        XCTAssertEqual(refilledFinal.discountText, "10.00")
        XCTAssertEqual(refilledFinal.normalizedAmounts?.discount, 1000)
        XCTAssertEqual(refilledFinal.normalizedAmounts?.final, 9000)

        // 清空原价后实付保留、优惠清空；再填原价按普通规则重算优惠。
        let clearedOriginal = copy.editingOriginalTotal("")
        XCTAssertEqual(clearedOriginal.finalTotalText, "80.00")
        XCTAssertEqual(clearedOriginal.originalTotalText, "")
        XCTAssertEqual(clearedOriginal.discountText, "")
        let refilledOriginal = clearedOriginal.editingOriginalTotal("95")
        XCTAssertEqual(refilledOriginal.finalTotalText, "80.00")
        XCTAssertEqual(refilledOriginal.discountText, "15.00")
        XCTAssertEqual(refilledOriginal.normalizedAmounts?.original, 9500)
        XCTAssertEqual(refilledOriginal.normalizedAmounts?.final, 8000)

        let discounted = copy.editingFinalTotal("90").editingDiscount("10").editingOriginalTotal("180")
        XCTAssertEqual(discounted.normalizedAmounts?.final, 17000)
        XCTAssertNil(copy.editingOriginalTotal("19").normalizedAmounts)

        bill.quantity = 2
        bill.pricingMode = BillPricingMode.unitPrice.rawValue
        bill.originalUnitPriceCents = 5000
        bill.unitPriceCents = 4000
        let unitCopy = BillPricingDraft(bill: bill, isDuplicate: true)
        XCTAssertEqual(unitCopy.editingOriginalUnit("60").unitPriceText, "50.00")
        XCTAssertEqual(unitCopy.editingUnitPrice("45").originalUnitText, "55.00")
        XCTAssertEqual(unitCopy.editingUnitPrice("45").normalizedAmounts?.discount, 2000)

        bill.discountAmountCents = 0
        bill.finalAmountCents = 10000
        bill.unitPriceCents = 5000
        let noDiscount = BillPricingDraft(bill: bill, isDuplicate: true)
        XCTAssertEqual(noDiscount.editingFinalTotal("110").originalTotalText, "110.00")
        XCTAssertEqual(noDiscount.editingOriginalTotal("90").normalizedAmounts?.final, 9000)
    }

    func testMigrationAndCopyPreserveTotalsAndDefaultQuantity() throws {
        let queue = try DatabaseQueue()
        try AppMigrator.makeMigrator().migrate(queue, upTo: "v37_client_source")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO bills (id,created_at,updated_at,device_id,title,original_amount_cents,
                  discount_amount_cents,final_amount_cents,category,payment_method,occurred_at)
                VALUES ('old',1,2,'test','账单',2000,200,1800,'shopping','cash',1)
                """)
        }
        try AppMigrator.migrate(queue)
        var bill = try queue.read { try XCTUnwrap(BillRecord.fetchOne($0, key: "old")) }
        XCTAssertEqual(bill.quantity, 1)
        XCTAssertEqual(bill.pricingMode, "totalDiscount")
        XCTAssertEqual(bill.finalAmountCents, 1800)
        XCTAssertEqual(bill.updatedAt, 2)
        bill.quantity = 3; bill.originalUnitPriceCents = 2000; bill.unitPriceCents = nil
        bill.originalAmountCents = 6000; bill.discountAmountCents = 1100; bill.finalAmountCents = 4900
        try queue.write { try bill.update($0) }
        let saved = try queue.read { try XCTUnwrap(BillRecord.fetchOne($0, key: "old")) }
        let copy = saved.duplicated(occurredAt: 3, deviceID: "copy")
        XCTAssertEqual(copy.quantity, 3)
        XCTAssertNil(copy.unitPriceCents)
        XCTAssertEqual(copy.pricingMode, "totalDiscount")
        XCTAssertEqual(copy.finalAmountCents, 4900)
        let encoded = try JSONEncoder().encode(copy)
        XCTAssertEqual(try JSONDecoder().decode(BillRecord.self, from: encoded).quantity, 3)
        let contract = try SyncEntityCatalog.entity("bills")
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "quantity")
        legacy.removeValue(forKey: "pricing_mode")
        let upgraded = try contract.upgrade(legacy, from: 3)
        XCTAssertEqual(upgraded["quantity"] as? Int, 1)
        XCTAssertEqual(upgraded["pricing_mode"] as? String, "totalDiscount")
        legacy["quantity"] = 0
        XCTAssertThrowsError(try contract.upgrade(legacy, from: 4))
    }
}
