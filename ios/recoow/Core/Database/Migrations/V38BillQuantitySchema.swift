import GRDB

enum V38BillQuantitySchema {
    nonisolated static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v38_bill_quantity") { db in
            try db.alter(table: "bills") { t in
                t.add(column: "quantity", .integer).notNull().defaults(to: 1)
                t.add(column: "pricing_mode", .text).notNull().defaults(to: "totalDiscount")
                t.add(column: "original_unit_price_cents", .integer)
                t.add(column: "unit_price_cents", .integer)
            }
        }
    }
}
