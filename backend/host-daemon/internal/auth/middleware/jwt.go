package middleware

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"

	"github.com/golang-jwt/jwt/v5"
)

var JwtSecret = []byte(getJwtSecret())

// UserLookup is registered by package auth during init() so JWT validation
// checks live DB existence, role, token_version, and must_change_password on
// every authenticated request without creating an import cycle.
var UserLookup func(username string) (role string, tokenVersion int, mustChangePassword bool, exists bool)

// getJwtSecret: JWT_SECRET env → persisted random key in data/jwt_secret → random per-run.
// No hardcoded default: a known fallback secret would let anyone forge tokens.
func getJwtSecret() string {
	if secret := os.Getenv("JWT_SECRET"); secret != "" {
		return secret
	}

	path := filepath.Join(".", "data", "jwt_secret")
	if data, err := os.ReadFile(path); err == nil && len(data) >= 32 {
		return string(data)
	}

	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err == nil {
		secret := hex.EncodeToString(raw)
		os.MkdirAll(filepath.Dir(path), 0700)
		os.WriteFile(path, []byte(secret), 0600)
		return secret
	}

	// Last resort: random per-run (tokens die on restart, better than a known secret)
	raw = make([]byte, 32)
	rand.Read(raw)
	return hex.EncodeToString(raw)
}

type contextKey string

const (
	UserContextKey = contextKey("username")
	RoleContextKey = contextKey("role")
)

const (
	AccessCookieName  = "lifeos_access"
	RefreshCookieName = "lifeos_refresh"
)

type Claims struct {
	Username     string `json:"username"`
	Role         string `json:"role"`
	TokenVersion int    `json:"tv"`
	jwt.RegisteredClaims
}

// ExtractAuthHeader returns the Bearer token header if present, otherwise wraps
// the HttpOnly access cookie as a Bearer value.
func ExtractAuthHeader(r *http.Request) string {
	if auth := r.Header.Get("Authorization"); auth != "" {
		return auth
	}
	if c, err := r.Cookie(AccessCookieName); err == nil && c.Value != "" {
		return "Bearer " + c.Value
	}
	return ""
}

func ValidateToken(authHeader string) (*Claims, bool) {
	parts := strings.Split(authHeader, " ")
	if len(parts) != 2 || parts[0] != "Bearer" {
		return nil, false
	}

	claims := &Claims{}
	token, err := jwt.ParseWithClaims(parts[1], claims, func(token *jwt.Token) (interface{}, error) {
		if _, ok := token.Method.(*jwt.SigningMethodHMAC); !ok {
			return nil, fmt.Errorf("unexpected signing method: %v", token.Header["alg"])
		}
		return JwtSecret, nil
	})
	if err != nil || !token.Valid || claims.Username == "" {
		return nil, false
	}
	return claims, true
}

func isAllowedDuringPasswordChange(path string) bool {
	return path == "/api/v1/auth/password" ||
		path == "/api/v1/auth/logout" ||
		path == "/api/v1/auth/me" ||
		path == "/api/v1/auth/refresh"
}

func authenticateRequest(r *http.Request) (context.Context, int, string) {
	claims, ok := ValidateToken(ExtractAuthHeader(r))
	if !ok {
		return nil, http.StatusUnauthorized, "Invalid token"
	}

	role := claims.Role
	if UserLookup != nil {
		dbRole, dbVersion, mustChange, exists := UserLookup(claims.Username)
		if !exists {
			return nil, http.StatusUnauthorized, "Invalid token"
		}
		if claims.TokenVersion != dbVersion {
			return nil, http.StatusUnauthorized, "Session revoked"
		}
		// Never trust the role inside the token — always use the live DB role.
		role = dbRole
		if mustChange && !isAllowedDuringPasswordChange(r.URL.Path) {
			return nil, http.StatusForbidden, "password_change_required"
		}
	}

	ctx := context.WithValue(r.Context(), UserContextKey, claims.Username)
	ctx = context.WithValue(ctx, RoleContextKey, role)
	return ctx, 0, ""
}

// RequireAuth validates the request token (Bearer header or HttpOnly cookie)
// and verifies live DB state. There is no localhost or Host-header bypass.
func RequireAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		// If WithAuthGate already authenticated this request, avoid redundant DB lookups.
		if existingUser, _ := r.Context().Value(UserContextKey).(string); existingUser != "" {
			next.ServeHTTP(w, r)
			return
		}
		ctx, status, msg := authenticateRequest(r)
		if status != 0 {
			if status == http.StatusUnauthorized {
				w.Header().Set("X-LifeOS-Auth-Error", "invalid_session")
			}
			http.Error(w, msg, status)
			return
		}
		next.ServeHTTP(w, r.WithContext(ctx))
	}
}

// WithAuthGate enforces global authentication for every /api/ route except an
// explicit public allowlist. There is no localhost or Host-header bypass.
func WithAuthGate(public []string, next http.Handler) http.Handler {
	publicSet := make(map[string]bool, len(public))
	var publicPrefixes []string
	for _, p := range public {
		if strings.HasSuffix(p, "*") {
			publicPrefixes = append(publicPrefixes, strings.TrimSuffix(p, "*"))
		} else if strings.HasSuffix(p, "/") {
			publicPrefixes = append(publicPrefixes, p)
		} else {
			publicSet[p] = true
		}
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/api/") && !publicSet[r.URL.Path] {
			isPublicPrefix := false
			for _, prefix := range publicPrefixes {
				if strings.HasPrefix(r.URL.Path, prefix) {
					isPublicPrefix = true
					break
				}
			}
			if !isPublicPrefix {
				ctx, status, msg := authenticateRequest(r)
				if status != 0 {
					if status == http.StatusUnauthorized {
						w.Header().Set("X-LifeOS-Auth-Error", "invalid_session")
					}
					http.Error(w, msg, status)
					return
				}
				next.ServeHTTP(w, r.WithContext(ctx))
				return
			}
		}
		next.ServeHTTP(w, r)
	})
}
