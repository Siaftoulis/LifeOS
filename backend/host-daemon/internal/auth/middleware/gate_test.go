package middleware

import (
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

func makeToken(role string) string {
	return makeTokenWithUser("tester", role, 0)
}

func makeTokenWithUser(username, role string, tv int) string {
	tok := jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.MapClaims{
		"username": username,
		"role":     role,
		"tv":       tv,
		"exp":      time.Now().Add(time.Hour).Unix(),
	})
	s, _ := tok.SignedString(JwtSecret)
	return s
}

func TestWithAuthGate(t *testing.T) {
	origLookup := UserLookup
	defer func() { UserLookup = origLookup }()
	UserLookup = nil

	next := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(200)
	})
	gate := WithAuthGate([]string{
		"/api/v1/auth/login", "/api/v1/auth/register",
		"/api/v1/auth/oauth/providers",
		"/api/v1/auth/oauth/github/start", "/api/v1/auth/oauth/github/callback",
		"/api/v1/auth/oauth/google/start", "/api/v1/auth/oauth/google/callback",
	}, next)

	cases := []struct {
		name       string
		path       string
		header     string
		wantStatus int
	}{
		{"private without token", "/api/v1/points/leaderboard", "", 401},
		{"private with garbage token", "/api/v1/points/leaderboard", "Bearer garbage", 401},
		{"private with valid token", "/api/v1/points/leaderboard", "Bearer " + makeToken("USER"), 200},
		{"login is public", "/api/v1/auth/login", "", 200},
		{"register is public", "/api/v1/auth/register", "", 200},
		{"oauth providers is public", "/api/v1/auth/oauth/providers", "", 200},
		{"oauth github start is public", "/api/v1/auth/oauth/github/start", "", 200},
		{"oauth google callback is public", "/api/v1/auth/oauth/google/callback", "", 200},
		{"ws live radar requires auth now", "/api/v1/radar/live", "", 401},
		{"markdown collab requires auth now", "/api/markdown/collab", "", 401},
		{"ws live radar works with token", "/api/v1/radar/live", "Bearer " + makeToken("USER"), 200},
		{"non-api path bypasses gate", "/", "", 200},
		{"static web assets", "/index.html", "", 200},
	}
	for _, c := range cases {
		req := httptest.NewRequest("GET", c.path, nil)
		if c.header != "" {
			req.Header.Set("Authorization", c.header)
		}
		rec := httptest.NewRecorder()
		gate.ServeHTTP(rec, req)
		if rec.Code != c.wantStatus {
			t.Errorf("%s: got %d, want %d", c.name, rec.Code, c.wantStatus)
		}
		if c.wantStatus == http.StatusUnauthorized && rec.Header().Get("X-LifeOS-Auth-Error") != "invalid_session" {
			t.Errorf("%s: missing X-LifeOS-Auth-Error header, got %q", c.name, rec.Header().Get("X-LifeOS-Auth-Error"))
		}
	}
}

func TestNoLocalhostBypassAndSpoofedHostRejected(t *testing.T) {
	origLookup := UserLookup
	defer func() { UserLookup = origLookup }()
	UserLookup = nil

	next := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(200)
	})
	gate := WithAuthGate(nil, next)

	for _, host := range []string{"localhost:50051", "127.0.0.1:50051", "pds-laptop-old.husky-forel.ts.net"} {
		req := httptest.NewRequest("GET", "/api/v1/auth/users", nil)
		req.Host = host
		req.RemoteAddr = "127.0.0.1:12345"
		rec := httptest.NewRecorder()
		gate.ServeHTTP(rec, req)
		if rec.Code != http.StatusUnauthorized {
			t.Errorf("loopback Host=%q without token: got %d, want 401", host, rec.Code)
		}
	}
}

func TestUserLookupEnforcesRoleVersionAndExistence(t *testing.T) {
	origLookup := UserLookup
	defer func() { UserLookup = origLookup }()

	var seenRole string
	next := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seenRole, _ = r.Context().Value(RoleContextKey).(string)
		w.WriteHeader(200)
	})
	gate := WithAuthGate(nil, next)

	// 1. Deleted user rejected
	UserLookup = func(username string) (string, int, bool, bool) {
		return "", 0, false, false
	}
	req := httptest.NewRequest("GET", "/api/v1/auth/me", nil)
	req.Header.Set("Authorization", "Bearer "+makeTokenWithUser("ghost", "ADMIN", 0))
	rec := httptest.NewRecorder()
	gate.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("deleted user token: got %d, want 401", rec.Code)
	}

	// 2. Old token_version rejected
	UserLookup = func(username string) (string, int, bool, bool) {
		return "ADMIN", 2, false, true
	}
	req = httptest.NewRequest("GET", "/api/v1/auth/me", nil)
	req.Header.Set("Authorization", "Bearer "+makeTokenWithUser("panospds", "ADMIN", 1))
	rec = httptest.NewRecorder()
	gate.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("revoked token_version: got %d, want 401", rec.Code)
	}

	// 3. Demoted admin gets DB role (USER), not token role (ADMIN)
	UserLookup = func(username string) (string, int, bool, bool) {
		return "USER", 2, false, true
	}
	req = httptest.NewRequest("GET", "/api/v1/auth/me", nil)
	req.Header.Set("Authorization", "Bearer "+makeTokenWithUser("panospds", "ADMIN", 2))
	rec = httptest.NewRecorder()
	gate.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || seenRole != "USER" {
		t.Fatalf("demoted admin: status=%d role=%q, want 200 & USER", rec.Code, seenRole)
	}

	// 4. must_change_password blocks normal routes but allows /api/v1/auth/password
	UserLookup = func(username string) (string, int, bool, bool) {
		return "ADMIN", 0, true, true
	}
	req = httptest.NewRequest("GET", "/api/v1/points/leaderboard", nil)
	req.Header.Set("Authorization", "Bearer "+makeTokenWithUser("panospds", "ADMIN", 0))
	rec = httptest.NewRecorder()
	gate.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("must_change_password route block: got %d, want 403", rec.Code)
	}
	req = httptest.NewRequest("POST", "/api/v1/auth/password", nil)
	req.Header.Set("Authorization", "Bearer "+makeTokenWithUser("panospds", "ADMIN", 0))
	rec = httptest.NewRecorder()
	gate.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("must_change_password should allow password route: got %d, want 200", rec.Code)
	}
}
