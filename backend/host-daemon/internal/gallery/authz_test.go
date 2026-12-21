package gallery

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"lifeos/host-daemon/internal/auth/middleware"
)

func withUser(r *http.Request, user, role string) *http.Request {
	ctx := context.WithValue(r.Context(), middleware.UserContextKey, user)
	ctx = context.WithValue(ctx, middleware.RoleContextKey, role)
	return r.WithContext(ctx)
}

func TestGalleryPerUserIsolation(t *testing.T) {
	dir := t.TempDir()
	if err := InitDB(dir); err != nil {
		t.Fatalf("InitDB: %v", err)
	}
	defer DB.Close()

	_, err := DB.Exec(`INSERT INTO assets (id, user_id, device_id, filename, type, created_at, size_bytes, filepath, hash, width, height, source, title, tags, colors, place)
		VALUES ('a1', 'alice', 'dev1', 'secret.jpg', 'PHOTO', '2026-12-20T00:00:00Z', 100, 'alice/secret.jpg', '', 10, 10, 'camera', 'Alice Photo', '[]', '[]', '')`)
	if err != nil {
		t.Fatalf("insert asset: %v", err)
	}

	// Anonymous request -> 401
	req := httptest.NewRequest(http.MethodGet, "/api/v1/gallery/assets", nil)
	rec := httptest.NewRecorder()
	handleAssets(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("anonymous list: got %d, want 401", rec.Code)
	}

	// Bob listing assets cannot see Alice's photo
	req = withUser(httptest.NewRequest(http.MethodGet, "/api/v1/gallery/assets?user_id=alice", nil), "bob", "USER")
	rec = httptest.NewRecorder()
	handleAssets(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("bob list: got %d, want 200", rec.Code)
	}
	var listResp struct {
		Count int `json:"count"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &listResp)
	if listResp.Count != 0 {
		t.Fatalf("bob saw %d assets belonging to alice", listResp.Count)
	}

	// Bob reading Alice's asset -> 403
	req = withUser(httptest.NewRequest(http.MethodGet, "/api/v1/gallery/asset?id=a1", nil), "bob", "USER")
	rec = httptest.NewRecorder()
	handleAsset(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("bob get alice asset: got %d, want 403", rec.Code)
	}

	// Bob deleting Alice's asset -> 403
	req = withUser(httptest.NewRequest(http.MethodDelete, "/api/v1/gallery/asset?id=a1", nil), "bob", "USER")
	rec = httptest.NewRecorder()
	handleAsset(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("bob delete alice asset: got %d, want 403", rec.Code)
	}

	// Alice reading her own asset -> 200
	req = withUser(httptest.NewRequest(http.MethodGet, "/api/v1/gallery/asset?id=a1", nil), "alice", "USER")
	rec = httptest.NewRecorder()
	handleAsset(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("alice get own asset: got %d, want 200", rec.Code)
	}
}
