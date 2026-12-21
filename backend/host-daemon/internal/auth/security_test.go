package auth

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestValidatePasswordPolicy(t *testing.T) {
	cases := []struct {
		pw      string
		user    string
		wantErr bool
	}{
		{"", "alice", true},
		{"            ", "alice", true},
		{"1234", "alice", true},
		{"shortpw123", "alice", true},
		{"password1234", "alice", true},
		{"123456789012", "alice", true},
		{"myalicepassword!", "alice", true},
		{strings.Repeat("a", 73), "alice", true},
		{"Str0ng!Passphrase#2026", "alice", false},
	}
	for _, c := range cases {
		err := ValidatePassword(c.pw, c.user)
		if (err != nil) != c.wantErr {
			t.Errorf("ValidatePassword(%q, %q) err=%v, wantErr=%v", c.pw, c.user, err, c.wantErr)
		}
	}
}

func TestSeedDoesNotOverwriteExistingPassword(t *testing.T) {
	user := "seedtest_" + time.Now().Format("150405.000000")
	strongPW := "MyStr0ng!UniquePass#99"
	if _, err := CreateUser(user, strongPW, "USER"); err != nil {
		t.Fatalf("CreateUser failed: %v", err)
	}
	defer DeleteUser(user)

	// Running seedAdminIfNeeded again must not overwrite existing users or passwords.
	seedAdminIfNeeded()
	if _, ok := AuthenticateUser(user, strongPW); !ok {
		t.Fatal("existing user password was overwritten or invalidated by seedAdminIfNeeded")
	}
}

func TestBruteForceLimiterAppliesToTailnetPeers(t *testing.T) {
	// Reset global limiter for clean isolated test
	loginLimiter.clear("100.120.1.2")
	clearKeyThrottle("ip:100.120.1.2")
	clearKeyThrottle("user:nonexistent_bf_user")

	var lastCode int
	for i := 0; i < 6; i++ {
		body := `{"username":"nonexistent_bf_user","password":"WrongPassword!123"}`
		req := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", bytes.NewBufferString(body))
		req.RemoteAddr = "100.120.1.2:5555" // tailnet peer
		rec := httptest.NewRecorder()
		HandleLogin(rec, req)
		lastCode = rec.Code
	}
	if lastCode != http.StatusTooManyRequests {
		t.Fatalf("expected 6th failed login from tailnet peer to return 429, got %d", lastCode)
	}

	// Per-username backoff must trigger across changing IPs
	req := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", bytes.NewBufferString(`{"username":"nonexistent_bf_user","password":"WrongPassword!123"}`))
	req.RemoteAddr = "100.120.99.99:5555"
	rec := httptest.NewRecorder()
	HandleLogin(rec, req)
	if rec.Code != http.StatusTooManyRequests {
		t.Fatalf("expected per-username backoff across new IP to return 429, got %d", rec.Code)
	}

	loginLimiter.clear("100.120.1.2")
	clearKeyThrottle("ip:100.120.1.2")
	clearKeyThrottle("user:nonexistent_bf_user")
}

func TestPublicProfilesHideEmailAndRoleAndNoWildcardCORS(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "/api/v1/auth/profiles", nil)
	req.RemoteAddr = "192.168.1.42:5555"
	rec := httptest.NewRecorder()
	HandlePublicProfiles(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rec.Code)
	}
	if got := rec.Header().Get("Access-Control-Allow-Origin"); got == "*" {
		t.Fatal("public profiles must not emit wildcard CORS header")
	}
	var items []map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &items); err != nil {
		t.Fatalf("invalid json: %v", err)
	}
	for _, it := range items {
		if _, has := it["email"]; has {
			t.Errorf("public profile leaked email: %+v", it)
		}
		if _, has := it["role"]; has {
			t.Errorf("public profile leaked role: %+v", it)
		}
	}
}

func TestSessionRevocationOnPasswordChangeAndRefreshRotation(t *testing.T) {
	uname := "sesstest_" + time.Now().Format("150405.000000")
	pw1 := "FirstStr0ng!Pass#2026"
	pw2 := "Sec0ndStr0ng!Pass#2026"
	u, err := CreateUser(uname, pw1, "USER")
	if err != nil {
		t.Fatalf("CreateUser: %v", err)
	}
	defer DeleteUser(uname)

	oldAccess, _, err := SignAccessToken(u)
	if err != nil {
		t.Fatalf("SignAccessToken: %v", err)
	}
	rt1, _, err := IssueRefreshToken(uname)
	if err != nil {
		t.Fatalf("IssueRefreshToken: %v", err)
	}

	// Rotate refresh token once
	_, rt2, _, err := RotateRefreshToken(rt1)
	if err != nil {
		t.Fatalf("RotateRefreshToken: %v", err)
	}
	// Reusing old refresh token must fail
	if _, _, _, err := RotateRefreshToken(rt1); err == nil {
		t.Fatal("reused refresh token must be rejected")
	}

	// Changing password bumps token_version and revokes all refresh tokens
	if err := ChangePassword(uname, pw1, pw2); err != nil {
		t.Fatalf("ChangePassword: %v", err)
	}
	_, dbTV, _, exists := GetUserAuthState(uname)
	if !exists || dbTV != u.TokenVersion+1 {
		t.Fatalf("expected token_version to bump to %d, got %d (exists=%v)", u.TokenVersion+1, dbTV, exists)
	}
	if _, _, _, err := RotateRefreshToken(rt2); err == nil {
		t.Fatal("refresh token issued before password change must be revoked")
	}
	_ = oldAccess
}
