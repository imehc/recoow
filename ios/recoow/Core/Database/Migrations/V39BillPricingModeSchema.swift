import GRDB

enum V39BillPricingModeSchema {
    nonisolated static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v39_bill_pricing_mode") { db in
            // 早期数量版本已记为 v38，但尚无优惠方式字段，必须追加迁移才能覆盖这些安装。
            if try !db.columns(in: "bills").contains(where: { $0.name == "pricing_mode" }) {
                try db.alter(table: "bills") { t in
                    t.add(column: "pricing_mode", .text).notNull().defaults(to: "totalDiscount")
                }
            }
        }
    }
}
