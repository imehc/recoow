package imehc.recoow.core.database

import android.database.sqlite.SQLiteDatabase
import androidx.room.Room
import androidx.test.platform.app.InstrumentationRegistry
import imehc.recoow.core.database.generated.RecoowDatabase
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SchemaTest {
    @Test fun quantitySchemaRepairsMissingPricingModeAndPreservesExistingMode() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        for (missingMode in listOf(true, false)) {
            val name = "schema-quantity-${java.util.UUID.randomUUID()}"
            val path = context.getDatabasePath(name)
            path.parentFile!!.mkdirs()
            val room = Room.databaseBuilder(context, RecoowDatabase::class.java, name)
                .addMigrations(*DatabaseMigrations.all.toTypedArray()).build()
            try {
                SQLiteDatabase.openOrCreateDatabase(path, null).use { db ->
                    instrumentation.context.assets.open("recoow-database-v3.sql").bufferedReader().useLines { lines ->
                        lines.map(String::trim).filter { it.isNotEmpty() && !it.startsWith("--") }.forEach { statement ->
                            db.execSQL(if (missingMode) statement.replace("`pricing_mode` TEXT NOT NULL DEFAULT 'totalDiscount', ", "") else statement)
                        }
                    }
                    db.execSQL("""INSERT INTO bills(id,created_at,updated_at,device_id,title,quantity,original_unit_price_cents,
                        original_amount_cents,discount_amount_cents,final_amount_cents,transaction_type,category,payment_method,occurred_at,settlement_status)
                        VALUES('old',1,2,'device','旧账单',3,2000,6000,1100,4900,'expense','shopping','cash',1,'active')""")
                    if (!missingMode) db.execSQL("UPDATE bills SET pricing_mode='unitPrice',unit_price_cents=1800,discount_amount_cents=600,final_amount_cents=5400")
                    db.execSQL("INSERT INTO sync_targets(scope,connectionId,accountId,generation,receivedCursor,appliedCursor,bootstrapWatermark,bootstrapAfter,bootstrapComplete,seeded,failureCount,nextAttemptAt) VALUES('scope','c','a','g',42,40,42,0,1,1,0,0)")
                    val json = """{"quantity":3,"final_amount_cents":4900,"future":9007199254740993}"""
                    val snapshot = if (missingMode) json else """{"quantity":3,"pricing_mode":"unitPrice","final_amount_cents":5400,"future":9007199254740993}"""
                    db.execSQL("INSERT INTO entity_snapshots(tableName,entityId,dataVersion,json) VALUES('bills','old',4,?)", arrayOf(snapshot))
                    for (id in listOf("waiting", "frozen")) db.execSQL("""INSERT INTO sync_outbox(scope,mutationId,tableName,entityId,operation,dataVersion,payloadJson,baseVersion,localChangeId,preparedJson,status,attemptCount)
                        VALUES('scope',?,'bills','old','update',4,?,0,1,?,'pending',0)""", arrayOf(id, json, if (id == "frozen") "immutable-request" else null))
                }
                val db = room.openHelper.writableDatabase
                assertEquals(DatabaseHost.VERSION, db.version)
                db.query("SELECT quantity,pricing_mode,original_amount_cents,final_amount_cents,updated_at FROM bills WHERE id='old'").use {
                    it.moveToFirst()
                    assertEquals(3L, it.getLong(0))
                    assertEquals(if (missingMode) "totalDiscount" else "unitPrice", it.getString(1))
                    assertEquals(6000L, it.getLong(2))
                    assertEquals(if (missingMode) 4900L else 5400L, it.getLong(3))
                    assertEquals(2L, it.getLong(4))
                }
                db.query("SELECT receivedCursor,appliedCursor FROM sync_targets WHERE scope='scope'").use {
                    it.moveToFirst(); assertEquals(42L, it.getLong(0)); assertEquals(40L, it.getLong(1))
                }
                db.query("SELECT json FROM entity_snapshots WHERE entityId='old'").use {
                    it.moveToFirst()
                    val mode = if (missingMode) "totalDiscount" else "unitPrice"
                    assertTrue(it.getString(0).contains("\"pricing_mode\":\"$mode\""))
                    assertTrue(it.getString(0).contains("9007199254740993"))
                }
                db.query("SELECT mutationId,payloadJson,preparedJson FROM sync_outbox ORDER BY mutationId").use {
                    it.moveToFirst(); assertEquals("frozen", it.getString(0)); assertEquals("immutable-request", it.getString(2))
                    assertFalse(it.getString(1).contains("pricing_mode"))
                    it.moveToNext(); assertEquals("waiting", it.getString(0))
                    assertTrue(it.getString(1).contains("\"pricing_mode\":\"totalDiscount\""))
                }
            } finally { room.close(); context.deleteDatabase(name) }
        }
    }

    @Test fun versionOneSchemaReopensWithoutLosingRowsOrSynchronizationState() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val name = "schema-history-${java.util.UUID.randomUUID()}"
        val path = context.getDatabasePath(name)
        path.parentFile!!.mkdirs()
        val room = Room.databaseBuilder(context, RecoowDatabase::class.java, name)
            .addMigrations(*DatabaseMigrations.all.toTypedArray()).build()
        try {
            SQLiteDatabase.openOrCreateDatabase(path, null).use { db ->
                instrumentation.context.assets.open("recoow-database-v1.sql").bufferedReader().useLines { lines ->
                    lines.map(String::trim).filter { it.isNotEmpty() && !it.startsWith("--") }.forEach { db.execSQL(it) }
                }
                db.execSQL("INSERT INTO decision_collections(id,created_at,updated_at,device_id,title,sync_status) VALUES('id',1,2,'device','title',0)")
                db.execSQL("""INSERT INTO bills(id,created_at,updated_at,device_id,title,original_amount_cents,
                    discount_amount_cents,final_amount_cents,transaction_type,category,payment_method,occurred_at,settlement_status)
                    VALUES('old',1,2,'device','旧账单',2000,123,1877,'expense','shopping','cash',1,'active')""")
                db.execSQL("INSERT INTO entity_snapshots(tableName,entityId,dataVersion,json) VALUES('bills','old',3,?)",
                    arrayOf("""{"final_amount_cents":1877,"future":9007199254740993}"""))
                db.execSQL("INSERT INTO sync_targets(scope,connectionId,accountId,generation,receivedCursor,appliedCursor,bootstrapWatermark,bootstrapAfter,bootstrapComplete,seeded,failureCount,nextAttemptAt) VALUES('scope','c','a','g',42,40,42,0,1,1,0,0)")
            }
            // 不预置 room_master_table，必须让 Room 自行校验历史 SQL 后才接受该数据库。
            val db = room.openHelper.writableDatabase
            assertEquals(DatabaseHost.VERSION, db.version)
            db.query("SELECT title FROM decision_collections WHERE id='id'").use { it.moveToFirst(); assertEquals("title", it.getString(0)) }
            db.query("SELECT quantity,pricing_mode,final_amount_cents FROM bills WHERE id='old'").use {
                it.moveToFirst(); assertEquals(1L, it.getLong(0)); assertEquals("totalDiscount", it.getString(1)); assertEquals(1877L, it.getLong(2))
            }
            db.query("SELECT json FROM entity_snapshots WHERE entityId='old'").use {
                it.moveToFirst(); val json = it.getString(0)
                assertTrue(json.contains("\"quantity\":1")); assertTrue(json.contains("\"pricing_mode\":\"totalDiscount\""))
                assertTrue(json.contains("1877")); assertTrue(json.contains("9007199254740993"))
            }
            db.query("SELECT receivedCursor,appliedCursor FROM sync_targets WHERE scope='scope'").use {
                it.moveToFirst(); assertEquals(42L, it.getLong(0)); assertEquals(40L, it.getLong(1))
            }
        } finally { room.close(); context.deleteDatabase(name) }
    }
}
