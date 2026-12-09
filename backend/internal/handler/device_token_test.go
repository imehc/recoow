package handler

import (
	"errors"
	"net/http"
	"testing"

	"github.com/imehc/recoow/backend/internal/config"
	"github.com/imehc/recoow/backend/internal/domain"
	"github.com/imehc/recoow/backend/internal/repository"
	"github.com/imehc/recoow/backend/internal/service"
)

func TestDeviceTokenRotation(t *testing.T) {
	t.Run("memory", func(t *testing.T) {
		env := newEnvWithStore(t, config.Config{BootstrapToken: "bootstrap-secret"}, repository.NewMemoryStore())
		checkDeviceTokenRotation(t, env)
	})
	t.Run("postgres", func(t *testing.T) {
		checkDeviceTokenRotation(t, newEnv(t))
	})
}

func checkDeviceTokenRotation(t *testing.T, env *testEnv) {
	t.Helper()
	const path = "/api/devices/current/token"
	owner, _ := env.initAccount(t)
	original, err := env.st.GetDeviceByTokenHash(service.HashToken(owner))
	if err != nil {
		t.Fatal(err)
	}
	next, err := service.NewDeviceToken()
	if err != nil {
		t.Fatal(err)
	}
	payload := map[string]string{"device_token": next}
	if resp, _ := env.request(t, http.MethodPut, path, owner, map[string]string{"device_token": "invalid"}); resp.Code != http.StatusBadRequest {
		t.Fatalf("invalid credential format was accepted: %d", resp.Code)
	}
	_, code := env.request(t, http.MethodPost, "/api/device-pairing-codes", owner, nil)
	pairing := decode[map[string]string](t, code)
	resp, body := env.request(t, http.MethodPost, "/api/pairing-sessions", "", pairing)
	if resp.Code != http.StatusOK {
		t.Fatalf("pairing login: %d", resp.Code)
	}
	session := decode[map[string]any](t, body)["access_token"].(string)
	if resp, _ := env.request(t, http.MethodPut, path, session, payload); resp.Code != http.StatusForbidden {
		t.Fatalf("web session can rotate a device token: %d", resp.Code)
	}
	if resp, _ := env.request(t, http.MethodPut, path, owner, payload); resp.Code != http.StatusNoContent || resp.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("rotation failed: %d", resp.Code)
	}
	if resp, body := env.request(t, http.MethodGet, "/api/devices", owner, nil); resp.Code != http.StatusUnauthorized ||
		decode[map[string]string](t, body)["code"] != "device_token_invalid" {
		t.Fatalf("old token not confirmed invalid: %d", resp.Code)
	}
	replaced, err := env.st.GetDeviceByTokenHash(service.HashToken(next))
	if err != nil || original.ID != replaced.ID || original.AccountID != replaced.AccountID || !replaced.IsOwner {
		t.Fatalf("rotation changed the device identity: %v", err)
	}
	if resp, _ := env.request(t, http.MethodPut, path, next, payload); resp.Code != http.StatusNoContent {
		t.Fatalf("could not confirm a completed rotation: %d", resp.Code)
	}
	if err := env.st.RotateDeviceToken(original.ID, service.HashToken(owner), service.HashToken(owner)); !errors.Is(err, domain.ErrConflict) {
		t.Fatalf("stale concurrent rotation changed the token: %v", err)
	}
	if resp, _ := env.request(t, http.MethodDelete, "/api/devices/"+original.ID, next, nil); resp.Code != http.StatusOK {
		t.Fatalf("could not revoke rotated device: %d", resp.Code)
	}
	if resp, body := env.request(t, http.MethodGet, "/api/devices", next, nil); resp.Code != http.StatusUnauthorized ||
		decode[map[string]string](t, body)["code"] != "device_token_invalid" {
		t.Fatalf("revoked token not confirmed invalid: %d", resp.Code)
	}
}

type unavailableCredentialStore struct{ domain.Store }

func (unavailableCredentialStore) GetDeviceByTokenHash([]byte) (domain.Device, error) {
	return domain.Device{}, errors.New("database connection interrupted")
}

func TestUnavailableCredentialsDoNotLookRevoked(t *testing.T) {
	env := newEnvWithStore(t, config.Config{}, unavailableCredentialStore{repository.NewMemoryStore()})
	resp, body := env.request(t, http.MethodGet, "/api/devices", "test-token", nil)
	if resp.Code != http.StatusServiceUnavailable || decode[map[string]string](t, body)["code"] != "" {
		t.Fatalf("database failure returned a credential rejection: %d", resp.Code)
	}
}
