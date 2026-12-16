package handler

import (
	"net/http"
	"strconv"

	"github.com/imehc/recoow/backend/internal/domain"
)

func (server *Server) handleCapabilities(writer http.ResponseWriter, request *http.Request) {
	device, _ := server.deviceFrom(request.Context())
	state, err := server.st.SyncState(device.AccountID)
	if err != nil {
		writeError(writer, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(writer, http.StatusOK, map[string]any{
		"protocol_version": 2, "account_id": device.AccountID, "dataset": state,
		"contracts": server.schemas.Contracts(), "schema_version": server.schemas.Version(),
		"features": []string{"revision", "receipts", "bootstrap", "media", "unknown_fields", "projections", "three_way_merge", "conflict_resolution", "clear_dataset", "manifest_bootstrap_v1", "change_history_v1", "mutation_origin_v1", "device_profiles_v1", "account_credentials_v1", "sync_status_v1"},
		"limits":   map[string]int64{"push_items": maxPushItems, "pull_entries": maxPullEntries, "media_bytes": maxMediaBytes},
	})
}

// handleSyncStatus 返回当前本端游标之后尚未拉取的记录数，以及最近一次云端变更的设备与时间。
func (server *Server) handleSyncStatus(writer http.ResponseWriter, request *http.Request) {
	device, _ := server.deviceFrom(request.Context())
	state, err := server.st.SyncState(device.AccountID)
	if err != nil {
		writeError(writer, http.StatusInternalServerError, err.Error())
		return
	}
	if generation := request.URL.Query().Get("generation"); generation != "" && generation != state.Generation {
		writeError(writer, http.StatusConflict, "reset_required")
		return
	}
	cursor, ok := syncQueryInteger(writer, request, "cursor", 0)
	if !ok {
		return
	}
	// 游标超出当前数据集范围说明本端状态已过期，需要重新引导而不是给出错误计数。
	if cursor < state.MinCursor || cursor > state.Head {
		writeError(writer, http.StatusConflict, "reset_required")
		return
	}
	status, err := server.st.SyncStatus(device.AccountID, state.Generation, cursor)
	if err != nil {
		if err == domain.ErrResetRequired {
			writeError(writer, http.StatusConflict, "reset_required")
		} else {
			writeError(writer, http.StatusInternalServerError, err.Error())
		}
		return
	}
	writeJSON(writer, http.StatusOK, status)
}

func (server *Server) handleClearDataset(writer http.ResponseWriter, request *http.Request) {
	device, _ := server.deviceFrom(request.Context())
	generation := request.URL.Query().Get("generation")
	if generation == "" {
		writeError(writer, http.StatusBadRequest, "generation required")
		return
	}
	state, err := server.st.ClearDataset(device.AccountID, generation)
	if err != nil {
		if err == domain.ErrResetRequired {
			writeError(writer, http.StatusConflict, "reset_required")
		} else {
			writeError(writer, http.StatusInternalServerError, err.Error())
		}
		return
	}
	writeJSON(writer, http.StatusOK, state)
}

func (server *Server) requireDataset(writer http.ResponseWriter, accountID, generation string) (domain.DatasetState, bool) {
	state, err := server.st.SyncState(accountID)
	if err != nil {
		writeError(writer, http.StatusInternalServerError, err.Error())
		return state, false
	}
	if state.Generation != generation {
		writeError(writer, http.StatusConflict, "reset_required")
		return state, false
	}
	return state, true
}

func syncQueryInteger(writer http.ResponseWriter, request *http.Request, name string, fallback int64) (int64, bool) {
	raw := request.URL.Query().Get(name)
	if raw == "" {
		return fallback, true
	}
	value, err := strconv.ParseInt(raw, 10, 64)
	if err != nil || value < 0 {
		writeError(writer, http.StatusBadRequest, "invalid "+name)
		return 0, false
	}
	return value, true
}

func (server *Server) handleBootstrap(writer http.ResponseWriter, request *http.Request) {
	device, _ := server.deviceFrom(request.Context())
	state, ok := server.requireDataset(writer, device.AccountID, request.URL.Query().Get("generation"))
	if !ok {
		return
	}
	watermark, ok := syncQueryInteger(writer, request, "watermark", state.Head)
	if !ok {
		return
	}
	after, ok := syncQueryInteger(writer, request, "after", 0)
	if !ok {
		return
	}
	limit, ok := syncQueryInteger(writer, request, "limit", 500)
	if !ok {
		return
	}
	page, err := server.st.Bootstrap(device.AccountID, domain.BootstrapRequest{
		Generation: state.Generation, Watermark: watermark, After: after, Limit: int(min(max(1, limit), maxPullEntries)),
	})
	if err != nil {
		if err == domain.ErrResetRequired {
			writeError(writer, http.StatusConflict, "reset_required")
		} else {
			writeError(writer, http.StatusInternalServerError, err.Error())
		}
		return
	}
	writeJSON(writer, http.StatusOK, page)
}
