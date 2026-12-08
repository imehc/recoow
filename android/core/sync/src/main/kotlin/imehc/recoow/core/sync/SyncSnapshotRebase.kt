package imehc.recoow.core.sync

import imehc.recoow.core.database.generated.EntityContracts
import kotlinx.serialization.json.*

/** 只把之后产生的本地编辑叠加到已确认快照上；int64 数值保持为 JSON 数字。 */
internal object SyncSnapshotRebase {
    internal fun equal(first: JsonElement?, second: JsonElement?): Boolean = when {
        first == null || second == null -> first == null && second == null
        first is JsonObject && second is JsonObject -> first.keys == second.keys && first.keys.all { equal(first[it], second[it]) }
        first is JsonArray && second is JsonArray -> first.size == second.size && first.indices.all { equal(first[it], second[it]) }
        first is JsonPrimitive && second is JsonPrimitive && !first.isString && !second.isString -> {
            val a = first.content.toBigDecimalOrNull()
            val b = second.content.toBigDecimalOrNull()
            if (a != null && b != null) a.compareTo(b) == 0 else first == second
        }
        else -> first == second
    }
    private fun storageFields(table: String) = if (table == "media_assets") setOf("storage_key", "storage_backend") else emptySet()
    private val settlement = setOf("quantity", "pricing_mode", "original_unit_price_cents", "unit_price_cents",
        "original_amount_cents", "discount_amount_cents", "final_amount_cents",
        "transaction_type", "category", "payment_method", "stored_value_account_id", "settlement_status",
        "group_buy_valid_until", "redeemed_at", "refund_reason")

    fun conflicts(table: String, base: JsonObject, local: JsonObject, remote: JsonObject): Boolean {
        fun deleted(fields: JsonObject) = fields["deleted_at"]?.takeIf { it != JsonNull }?.jsonPrimitive?.long?.let { it > 0 } == true
        if (deleted(base) != deleted(local) || deleted(base) != deleted(remote)) return true
        val ignored = EntityContracts.registry.entity(table).fields.filter { it.binary || it.derived }.map { it.name }.toSet() +
            setOf("id", "created_at", "updated_at", "device_id", "deleted_at", "server_version", "sync_status", "stored_value_effects")
        val changed = local.keys.filter { it !in ignored + storageFields(table) && !equal(local[it], base[it]) }.toMutableSet()
        if (table == "bills" && changed.any { it in settlement }) {
            if (settlement.any { !equal(remote[it], base[it]) } && settlement.any { !equal(remote[it], local[it]) }) return true
            changed.removeAll(settlement)
        }
        return changed.any { !equal(remote[it], base[it]) && !equal(local[it], remote[it]) }
    }

    fun snapshot(table: String, base: JsonObject, local: JsonObject, remote: JsonObject): JsonObject {
        val ignored = EntityContracts.registry.entity(table).fields.filter { it.binary || it.derived }.map { it.name }.toSet() +
            setOf("id", "created_at", "server_version", "sync_status", "stored_value_effects")
        val changed = local.keys.filter { it !in ignored + storageFields(table) && !equal(local[it], base[it]) }.toMutableSet()
        if (table == "bills" && changed.any { it in settlement }) changed.addAll(settlement)
        val result = remote.toMutableMap()
        for (field in changed) local[field]?.let { result[field] = it } ?: result.remove(field)
        for (field in listOf("updated_at", "device_id", "deleted_at")) local[field]?.let { result[field] = it } ?: result.remove(field)
        if (table == "bills") {
            val effects = remote["stored_value_effects"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content
                ?.let { Json.parseToJsonElement(it).jsonObject.mapValues { entry -> entry.value.jsonPrimitive.long }.toMutableMap() } ?: mutableMapOf()
            val timestamp = local.getValue("updated_at").jsonPrimitive.long
            for ((fields, subtract) in listOf(remote to true, JsonObject(result) to false)) {
                val id = fields["stored_value_account_id"]?.takeIf { it != JsonNull }?.jsonPrimitive?.content ?: continue
                if (id.isEmpty()) continue
                val delta = balanceDelta(fields, timestamp).let { if (subtract) Math.negateExact(it) else it }
                val total = Math.addExact(effects[id] ?: 0, delta)
                if (total == 0L) effects.remove(id) else effects[id] = total
            }
            result["stored_value_effects"] = JsonPrimitive(buildJsonObject { effects.toSortedMap().forEach { (id, value) -> put(id, value) } }.toString())
        }
        return JsonObject(result)
    }

    private fun balanceDelta(fields: JsonObject, timestamp: Long): Long {
        fun text(key: String) = fields[key]?.takeIf { it != JsonNull }?.jsonPrimitive?.content
        fun number(key: String) = fields[key]?.takeIf { it != JsonNull }?.jsonPrimitive?.long
        if (number("deleted_at") != null || text("settlement_status") == "refunded") return 0
        val type = text("transaction_type")
        if (type == "expense" && text("category") == "groupBuy" && text("settlement_status") == "active" &&
            number("group_buy_valid_until")?.let { it < timestamp } == true) return 0
        return when (type) { "expense" -> number("original_amount_cents") ?: 0
            "storedValueUse" -> Math.negateExact(number("final_amount_cents") ?: 0); else -> 0 }
    }
}
