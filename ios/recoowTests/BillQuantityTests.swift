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
