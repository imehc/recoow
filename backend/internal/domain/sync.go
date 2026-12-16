package domain

import (
	"encoding/json"
	"errors"
)

var ErrResetRequired = errors.New("reset_required")

type RowReference struct {
	Table string
	ID    string
}

type DatasetState struct {
	Generation string `json:"generation"`
	Head       int64  `json:"head"`
	MinCursor  int64  `json:"minCursor"`
}

// SyncStatus 是本端游标视角下的云端同步概况，不包含记录内容。
type SyncStatus struct {
	Generation     string      `json:"generation"`
	Head           int64       `json:"head"`
	Cursor         int64       `json:"cursor"`
	PendingRecords int64       `json:"pending_records"`
	LastChange     *LastChange `json:"last_change"`
}

type LastChange struct {
	DeviceID     string `json:"device_id"`
	DeviceName   string `json:"device_name"`
	Client       string `json:"client"`
	AcceptedAtMs int64  `json:"accepted_at_ms"`
}

type BootstrapRequest struct {
	Generation string
	Watermark  int64
	After      int64
	Limit      int
}

type BootstrapPage struct {
	Entries    []Change `json:"entries"`
	Generation string   `json:"generation"`
	Watermark  int64    `json:"watermark"`
	Cursor     int64    `json:"cursor"`
	More       bool     `json:"more"`
}

// SnapshotQuery 拉取按固定水位清单选出的不可变修订。
type SnapshotQuery struct {
	Generation string  `json:"generation"`
	Watermark  int64   `json:"watermark"`
	Versions   []int64 `json:"versions"`
}

type ManifestEntry struct {
	Change
	Digest   string                     `json:"digest"`
	Metadata map[string]json.RawMessage `json:"metadata"`
}

type ManifestPage struct {
	Entries       []ManifestEntry `json:"entries"`
	Generation    string          `json:"generation"`
	Watermark     int64           `json:"watermark"`
	Cursor        int64           `json:"cursor"`
	More          bool            `json:"more"`
	DigestVersion int             `json:"digestVersion"`
}

type MutationReceipt struct {
	AccountID   string
	MutationID  string
	RequestHash string
	Result      PushResult
}

type RevisionTransaction interface {
	SupportsTable(table string) bool
	ReadRow(table, id string) (Row, bool, error)
	ReadRevision(table, id string, version int64) (Row, bool, error)
	WriteRow(item PushItem) (Row, error)
	WriteChangeEvent(event ChangeEvent) (ChangeEvent, error)
	ReadReceipt(id string) (MutationReceipt, bool, error)
	WriteReceipt(receipt MutationReceipt) error
	AllRows(table string, includeDeleted bool) ([]Row, error)
}
