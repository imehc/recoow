package schema

import (
	"encoding/json"
	"testing"
)

func TestBillQuantityUpgradeAndValidation(t *testing.T) {
	registry, err := LoadOpenAPI("../../../openapi/openapi.yaml")
	if err != nil {
		t.Fatal(err)
	}
	snapshot := map[string]any{"id": "bill", "created_at": 1, "updated_at": 1, "device_id": "test",
		"title": "商品", "original_amount_cents": 6000, "discount_amount_cents": 1100,
		"final_amount_cents": 4900, "transaction_type": "expense", "category": "shopping",
		"payment_method": "cash", "occurred_at": 1, "settlement_status": "active",
		"unknown": map[string]any{"keep": true}}
	raw, _ := json.Marshal(snapshot)
	upgraded, err := registry.Normalize("bills", 3, raw)
	if err != nil {
		t.Fatal(err)
	}
	var values map[string]json.RawMessage
	_ = json.Unmarshal(upgraded, &values)
	if string(values["quantity"]) != "1" || string(values["final_amount_cents"]) != "4900" || values["unknown"] == nil || string(values["pricing_mode"]) != `"totalDiscount"` {
		t.Fatal(string(upgraded))
	}
	snapshot["quantity"] = 3
	snapshot["pricing_mode"] = "unitPrice"
	snapshot["original_unit_price_cents"] = 2000
	snapshot["unit_price_cents"] = 1800
	raw, _ = json.Marshal(snapshot)
	if _, err := registry.Normalize("bills", 4, raw); err != nil {
		t.Fatal(err)
	}
	for _, invalid := range []any{0, -1, 1.5, "3", nil} {
		snapshot["quantity"] = invalid
		raw, _ = json.Marshal(snapshot)
		if _, err := registry.Normalize("bills", 4, raw); err == nil {
			t.Fatalf("accepted quantity %v", invalid)
		}
	}
	snapshot["quantity"] = 3
	snapshot["pricing_mode"] = "invalidMode"
	raw, _ = json.Marshal(snapshot)
	if _, err := registry.Normalize("bills", 4, raw); err == nil {
		t.Fatalf("accepted invalid pricing_mode")
	}
}
