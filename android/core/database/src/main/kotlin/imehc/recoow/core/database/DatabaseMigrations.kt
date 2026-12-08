package imehc.recoow.core.database

import androidx.room.migration.Migration
import kotlinx.serialization.json.*

/** 版本 1 是 Android 的首个数据库，此后每提升一次 schema 版本都要补写显式迁移。 */
object DatabaseMigrations {
    val all: List<Migration> = listOf(object : Migration(1, 2) {
        override fun migrate(db: androidx.sqlite.db.SupportSQLiteDatabase) {
            db.execSQL("ALTER TABLE sync_outbox ADD COLUMN originJson TEXT")
            db.execSQL("CREATE TABLE IF NOT EXISTS record_origins (table_name TEXT NOT NULL, entity_id TEXT NOT NULL, device_id TEXT NOT NULL, updated_at INTEGER NOT NULL, origin_json TEXT, PRIMARY KEY(table_name, entity_id))")
        }
    }, object : Migration(2, 3) {
        override fun migrate(db: androidx.sqlite.db.SupportSQLiteDatabase) {
            db.execSQL("ALTER TABLE bills ADD COLUMN quantity INTEGER NOT NULL DEFAULT 1")
            db.execSQL("ALTER TABLE bills ADD COLUMN pricing_mode TEXT NOT NULL DEFAULT 'totalDiscount'")
            db.execSQL("ALTER TABLE bills ADD COLUMN original_unit_price_cents INTEGER")
            db.execSQL("ALTER TABLE bills ADD COLUMN unit_price_cents INTEGER")
        }
    }, object : Migration(3, 4) {
        override fun migrate(db: androidx.sqlite.db.SupportSQLiteDatabase) {
            // 早期数量版本的 v3 尚无优惠方式字段，保留原金额并补齐整单优惠默认值。
            val hasPricingMode = db.query("PRAGMA table_info(bills)").use { cursor ->
                var found = false
                while (cursor.moveToNext()) if (cursor.getString(1) == "pricing_mode") found = true
                found
            }
            if (!hasPricingMode) db.execSQL("ALTER TABLE bills ADD COLUMN pricing_mode TEXT NOT NULL DEFAULT 'totalDiscount'")
            // 列表与编辑使用本地快照；只补缺失字段，不重新计算金额或改动历史来源。
            val snapshots = db.query("SELECT entityId,json FROM entity_snapshots WHERE tableName='bills'").use { cursor ->
                buildList { while (cursor.moveToNext()) add(cursor.getString(0) to cursor.getString(1)) }
            }
            for ((id, json) in snapshots) withBillPricingDefaults(json)?.let { patched ->
                db.execSQL("UPDATE entity_snapshots SET json=? WHERE tableName='bills' AND entityId=?", arrayOf(patched, id))
            }
            // 已冻结的请求必须保留原始字节和版本，避免同一 mutationId 改变语义。
            val pending = db.query("SELECT scope,mutationId,payloadJson FROM sync_outbox WHERE tableName='bills' AND dataVersion=4 AND preparedJson IS NULL").use { cursor ->
                buildList { while (cursor.moveToNext()) add(Triple(cursor.getString(0), cursor.getString(1), cursor.getString(2))) }
            }
            for ((scope, mutation, json) in pending) withBillPricingDefaults(json)?.let { patched ->
                db.execSQL("UPDATE sync_outbox SET payloadJson=? WHERE scope=? AND mutationId=?", arrayOf(patched, scope, mutation))
            }
        }

        private fun withBillPricingDefaults(json: String): String? {
            val snapshot = Json.parseToJsonElement(json).jsonObject
            if ("quantity" in snapshot && "pricing_mode" in snapshot) return null
            return JsonObject(snapshot.toMutableMap().apply {
                putIfAbsent("quantity", JsonPrimitive(1))
                putIfAbsent("pricing_mode", JsonPrimitive("totalDiscount"))
            }).toString()
        }
    })
}
