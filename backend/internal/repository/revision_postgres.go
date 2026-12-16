package repository

import (
	"database/sql"
	"encoding/json"
	"errors"
	"github.com/imehc/recoow/backend/internal/domain"
	"github.com/imehc/recoow/backend/internal/repository/sqlgen"
	"github.com/imehc/recoow/backend/internal/service"
)

type postgresRevision struct {
	store       *postgresStore
	transaction *storeTx
	accountID   string
	generation  string
	submission  *domain.SubmissionSource
	directEdit  bool
}

const syncRowColumns = "table_name, id, snapshot, updated_at_ms, device_id, deleted_at_ms, version, data_version"

func scanSyncRow(scanner rowScanner) (domain.Row, error) {
	var row domain.Row
	var snapshot sql.NullString
	err := scanner.Scan(
		&row.Table,
		&row.ID,
		&snapshot,
		&row.UpdatedAtMs,
		&row.DeviceID,
		&row.DeletedAtMs,
		&row.Version,
		&row.DataVersion,
	)
	if snapshot.Valid {
		row.Snapshot = json.RawMessage(snapshot.String)
	}
	return row, err
}

func (adapter postgresRevision) ReadRow(table, id string) (domain.Row, bool, error) {
	row, err := scanSyncRow(adapter.transaction.QueryRow(
		"SELECT "+syncRowColumns+" FROM row_state WHERE account_id = ? AND table_name = ? AND id = ?",
		adapter.accountID, table, id,
	))
	if errors.Is(err, sql.ErrNoRows) {
		return domain.Row{}, false, nil
	}
	if err == nil {
		row.AccountID = adapter.accountID
	}
	return row, err == nil, err
}

func (adapter postgresRevision) WriteRow(item domain.PushItem) (domain.Row, error) {
	row := domain.Row{
		AccountID: adapter.accountID,
		Table:     item.Table, ID: item.ID, Snapshot: item.Snapshot, UpdatedAtMs: item.UpdatedAtMs,
		DeviceID: item.DeviceID, DataVersion: item.DataVersion,
	}
	if row.DataVersion == 0 {
		row.DataVersion = 1
	}
	if item.Operation == domain.OpDelete {
		row.DeletedAtMs = item.UpdatedAtMs
	}
	err := adapter.transaction.QueryRow("UPDATE account SET next_version = next_version + 1 WHERE id = ? RETURNING next_version - 1", adapter.accountID).
		Scan(&row.Version)
	if err != nil {
		return domain.Row{}, err
	}
	var snapshot any
	if len(row.Snapshot) > 0 {
		snapshot = string(row.Snapshot)
	}
	err = adapter.store.upsertBusinessRow(adapter.transaction, row)
	if err != nil {
		return domain.Row{}, err
	}
	change := service.ChangeFromRow(row)
	_, err = adapter.transaction.Exec(
		`INSERT INTO change_log (account_id, version, table_name, id, operation, updated_at_ms, device_id, deleted,
		 deleted_at_ms, snapshot, data_version) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
		adapter.accountID,
		change.Version,
		change.Table,
		change.ID,
		string(change.Operation),
		change.UpdatedAtMs,
		change.DeviceID,
		boolInt(change.Deleted),
		change.DeletedAtMs,
		snapshot,
		change.DataVersion,
	)
	return row, err
}

func (adapter postgresRevision) ReadRevision(table, id string, version int64) (domain.Row, bool, error) {
	row, err := scanSyncRow(adapter.transaction.QueryRow(
		"SELECT "+syncRowColumns+" FROM change_log WHERE account_id = ? AND table_name = ? AND id = ? AND version = ?",
		adapter.accountID, table, id, version,
	))
	if errors.Is(err, sql.ErrNoRows) {
		return domain.Row{}, false, nil
	}
	row.AccountID = adapter.accountID
	return row, err == nil, err
}

func (adapter postgresRevision) ReadReceipt(id string) (domain.MutationReceipt, bool, error) {
	receipt := domain.MutationReceipt{AccountID: adapter.accountID, MutationID: id}
	var result string
	err := adapter.transaction.QueryRow(
		"SELECT request_hash, result_json FROM mutation_receipts WHERE account_id = ? AND mutation_id = ?",
		adapter.accountID, id,
	).Scan(&receipt.RequestHash, &result)
	if errors.Is(err, sql.ErrNoRows) {
		return receipt, false, nil
	}
	if err != nil {
		return receipt, false, err
	}
	err = json.Unmarshal([]byte(result), &receipt.Result)
	return receipt, err == nil, err
}

func (adapter postgresRevision) WriteReceipt(receipt domain.MutationReceipt) error {
	result, err := json.Marshal(receipt.Result)
	if err != nil {
		return err
	}
	_, err = adapter.transaction.Exec(
		"INSERT INTO mutation_receipts (account_id, mutation_id, request_hash, result_json) VALUES (?, ?, ?, ?)",
		adapter.accountID,
		receipt.MutationID,
		receipt.RequestHash,
		string(result),
	)
	return err
}

func (adapter postgresRevision) AllRows(table string, includeDeleted bool) ([]domain.Row, error) {
	rows, err := adapter.transaction.Query(
		"SELECT "+syncRowColumns+" FROM row_state WHERE account_id = ? AND table_name = ? AND (? OR deleted_at_ms = 0)",
		adapter.accountID, table, includeDeleted)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []domain.Row{}
	for rows.Next() {
		row, err := scanSyncRow(rows)
		if err != nil {
			return nil, err
		}
		row.AccountID = adapter.accountID
		result = append(result, row)
	}
	return result, rows.Err()
}

func (storage *postgresStore) SyncState(accountID string) (domain.DatasetState, error) {
	storage.mu.Lock()
	defer storage.mu.Unlock()
	return storage.syncStateLocked(accountID)
}

func (storage *postgresStore) syncStateLocked(accountID string) (domain.DatasetState, error) {
	tx, beginErr := storage.beginAccount(accountID)
	if beginErr != nil {
		return domain.DatasetState{}, beginErr
	}
	defer tx.Rollback()
	state, err := sqlgen.New(tx.Tx).GetSyncState(storage.ctx, accountID)
	return domain.DatasetState{Generation: state.Generation, MinCursor: state.MinCursor, Head: state.Head}, err
}

func (storage *postgresStore) SyncStatus(accountID, generation string, cursor int64) (domain.SyncStatus, error) {
	storage.mu.Lock()
	defer storage.mu.Unlock()
	tx, err := storage.beginAccount(accountID)
	if err != nil {
		return domain.SyncStatus{}, err
	}
	defer tx.Rollback()
	syncState, err := sqlgen.New(tx.Tx).GetSyncState(storage.ctx, accountID)
	if err != nil {
		return domain.SyncStatus{}, err
	}
	stateGeneration, head := syncState.Generation, syncState.Head
	if generation != "" && generation != stateGeneration {
		return domain.SyncStatus{}, domain.ErrResetRequired
	}
	if cursor < 0 || cursor > head {
		return domain.SyncStatus{}, domain.ErrResetRequired
	}
	status := domain.SyncStatus{Generation: stateGeneration, Head: head, Cursor: cursor}
	rows, err := tx.Query(
		`SELECT COUNT(*) FROM (SELECT DISTINCT table_name, id FROM change_log
		 WHERE account_id = ? AND version > ? AND version <= ?) AS pending`,
		accountID, cursor, head,
	)
	if err != nil {
		return domain.SyncStatus{}, err
	}
	if rows.Next() {
		if err := rows.Scan(&status.PendingRecords); err != nil {
			rows.Close()
			return domain.SyncStatus{}, err
		}
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return domain.SyncStatus{}, err
	}
	rows.Close()
	var accepted sql.NullInt64
	change := domain.LastChange{Client: "unknown"}
	err = tx.QueryRow(
		`SELECT accepted_at_ms,
		        COALESCE(NULLIF(submission->>'deviceId', ''), NULLIF(original_source->>'deviceId', ''), ''),
		        COALESCE(NULLIF(submission->>'deviceName', ''), NULLIF(original_source->>'deviceName', ''), ''),
		        COALESCE(NULLIF(submission->>'client', ''), NULLIF(original_source->>'client', ''), 'unknown')
		 FROM change_events WHERE account_id = ? AND generation = ? AND version <= ?
		 ORDER BY version DESC LIMIT 1`,
		accountID, stateGeneration, head,
	).Scan(&accepted, &change.DeviceID, &change.DeviceName, &change.Client)
	if err != nil && err != sql.ErrNoRows {
		return domain.SyncStatus{}, err
	}
	if err == nil {
		if accepted.Valid {
			change.AcceptedAtMs = accepted.Int64
		}
		if change.DeviceName == "" && change.DeviceID != "" {
			var name string
			if nameErr := tx.QueryRow("SELECT name FROM devices WHERE id = ? AND account_id = ?", change.DeviceID, accountID).Scan(&name); nameErr == nil {
				change.DeviceName = name
			}
		}
		status.LastChange = &change
	}
	return status, nil
}

func (storage *postgresStore) Bootstrap(accountID string, request domain.BootstrapRequest) (domain.BootstrapPage, error) {
	storage.mu.Lock()
	defer storage.mu.Unlock()
	tx, beginErr := storage.beginAccount(accountID)
	if beginErr != nil {
		return domain.BootstrapPage{}, beginErr
	}
	defer tx.Rollback()
	var generation string
	if err := tx.QueryRow("SELECT generation FROM sync_metadata WHERE account_id = ? FOR SHARE", accountID).Scan(&generation); err != nil {
		return domain.BootstrapPage{}, err
	}
	syncState, err := sqlgen.New(tx.Tx).GetSyncState(storage.ctx, accountID)
	if err != nil {
		return domain.BootstrapPage{}, err
	}
	state := domain.DatasetState{Generation: generation, Head: syncState.Head, MinCursor: syncState.MinCursor}
	if err := service.ValidateBootstrap(state, request); err != nil {
		return domain.BootstrapPage{}, err
	}
	rows, err := tx.Query(
		`SELECT table_name, id, snapshot, updated_at_ms, device_id, deleted_at_ms, version, data_version
		 FROM change_log WHERE account_id = ? AND version IN
		 (SELECT MAX(version) FROM change_log WHERE account_id = ? AND version <= ? GROUP BY table_name, id)
		 AND version > ? ORDER BY version LIMIT ?`,
		accountID,
		accountID,
		request.Watermark,
		request.After,
		request.Limit+1,
	)
	if err != nil {
		return domain.BootstrapPage{}, err
	}
	defer rows.Close()
	page := domain.BootstrapPage{
		Entries: []domain.Change{}, Generation: state.Generation, Watermark: request.Watermark, Cursor: request.After,
	}
	for rows.Next() {
		if len(page.Entries) == request.Limit {
			page.More = true
			break
		}
		row, err := scanSyncRow(rows)
		if err != nil {
			return domain.BootstrapPage{}, err
		}
		row.AccountID = accountID
		page.Entries = append(page.Entries, service.ChangeFromRow(row))
		page.Cursor = row.Version
	}
	return page, rows.Err()
}
