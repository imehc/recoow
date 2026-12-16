package handler

import (
	"net/http"
	"testing"

	"github.com/imehc/recoow/backend/internal/domain"
)

func TestSyncStatusCountsDistinctPendingRecordsAndReportsLastDevice(t *testing.T) {
	e := newEnv(t)
	token, _ := e.initAccount(t)
	state, err := e.st.SyncState(e.accountID)
	if err != nil {
		t.Fatal(err)
	}
	items := []domain.PushItem{
		item(t, "bills", "bill-1", domain.OpInsert, 1000, "dev"),
		item(t, "bills", "bill-1", domain.OpUpdate, 2000, "dev"),
		item(t, "bills", "bill-2", domain.OpInsert, 3000, "dev"),
	}
	if resp, body := e.request(t, http.MethodPost, "/api/sync/mutations", token, map[string]any{"items": items}); resp.Code != http.StatusOK {
		t.Fatalf("push failed: %d %s", resp.Code, body)
	}
	_, devicesData := e.request(t, http.MethodGet, "/api/devices", token, nil)
	devices := decode[struct {
		Devices []deviceView `json:"devices"`
	}](t, devicesData)
	if len(devices.Devices) != 1 {
		t.Fatalf("expected owner device, got %+v", devices.Devices)
	}

	resp, data := e.request(t, http.MethodGet, "/api/sync/status?generation="+state.Generation+"&cursor=0", token, nil)
	if resp.Code != http.StatusOK {
		t.Fatalf("status failed: %d %s", resp.Code, data)
	}
	status := decode[domain.SyncStatus](t, data)
	if status.PendingRecords != 2 || status.Generation != state.Generation || status.Cursor != 0 {
		t.Fatalf("unexpected pending status: %+v", status)
	}
	if status.LastChange == nil || status.LastChange.DeviceID != devices.Devices[0].ID ||
		status.LastChange.DeviceName == "" || status.LastChange.AcceptedAtMs <= 0 {
		t.Fatalf("unexpected last change: %+v", status.LastChange)
	}

	after, err := e.st.SyncState(e.accountID)
	if err != nil {
		t.Fatal(err)
	}
	resp, data = e.request(t, http.MethodGet, "/api/sync/status?generation="+after.Generation+"&cursor="+itoa(after.Head), token, nil)
	if resp.Code != http.StatusOK {
		t.Fatalf("up-to-date status failed: %d %s", resp.Code, data)
	}
	upToDate := decode[domain.SyncStatus](t, data)
	if upToDate.PendingRecords != 0 || upToDate.LastChange == nil {
		t.Fatalf("expected caught-up status with last change: %+v", upToDate)
	}

	if resp, _ := e.request(t, http.MethodGet, "/api/sync/status?generation=stale&cursor=0", token, nil); resp.Code != http.StatusConflict {
		t.Fatalf("stale generation should conflict, got %d", resp.Code)
	}
	if resp, _ := e.request(t, http.MethodGet, "/api/sync/status?cursor=999", token, nil); resp.Code != http.StatusConflict {
		t.Fatalf("out-of-range cursor should conflict, got %d", resp.Code)
	}
}

func itoa(value int64) string {
	if value == 0 {
		return "0"
	}
	digits := make([]byte, 0, 20)
	for value > 0 {
		digits = append([]byte{byte('0' + value%10)}, digits...)
		value /= 10
	}
	return string(digits)
}
