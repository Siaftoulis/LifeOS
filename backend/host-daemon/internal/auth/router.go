package auth

import (
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"lifeos/host-daemon/internal/auth/middleware"
)

const (
	AccessTokenTTL = 1 * time.Hour
	maxLimiterKeys = 10000
)

func RegisterRoutes(mux *http.ServeMux) {
	mux.HandleFunc("/api/v1/auth/login", HandleLogin)
	mux.HandleFunc("/api/v1/auth/refresh", HandleRefresh)
	mux.HandleFunc("/api/v1/auth/logout", HandleLogout)
	mux.HandleFunc("/api/v1/auth/register", HandleRegister)
	mux.HandleFunc("/api/v1/auth/profiles", HandlePublicProfiles)
	mux.HandleFunc("/api/v1/auth/me", middleware.RequireAuth(HandleMe))
	mux.HandleFunc("/api/v1/auth/lock", HandleLock)
	mux.HandleFunc("/api/v1/auth/users", middleware.RequireAuth(HandleUsers))
	mux.HandleFunc("/api/v1/auth/profile", middleware.RequireAuth(HandleProfile))
	mux.HandleFunc("/api/v1/auth/password", middleware.RequireAuth(HandlePassword))
	mux.HandleFunc("/api/v1/auth/online", middleware.RequireAuth(HandleOnlineUsers))
	mux.HandleFunc("/api/v1/auth/heartbeat", middleware.RequireAuth(HandleHeartbeat))
	mux.HandleFunc("/api/v1/auth/audit", middleware.RequireAuth(HandleLoginAudit))
	mux.HandleFunc("/api/v1/notifications", middleware.RequireAuth(HandleNotifications))
}

type LoginRequest struct {
	Username   string `json:"username"`
	Password   string `json:"password"`
	RememberMe bool   `json:"remember_me"`
}

// ipLimiter provides bounded in-memory sliding-window limiting.
type ipLimiter struct {
	mu     sync.Mutex
	fails  map[string][]time.Time
	window time.Duration
	limit  int
}

func newWindowLimiter(limit int, window time.Duration) *ipLimiter {
	return &ipLimiter{
		fails:  make(map[string][]time.Time),
		window: window,
		limit:  limit,
	}
}

var (
	loginLimiter    = newWindowLimiter(5, 5*time.Minute)
	profilesLimiter = newWindowLimiter(20, 1*time.Minute)
)

func (l *ipLimiter) win() time.Duration {
	if l.window <= 0 {
		return 5 * time.Minute
	}
	return l.window
}

func (l *ipLimiter) max() int {
	if l.limit <= 0 {
		return 5
	}
	return l.limit
}

func (l *ipLimiter) pruneLocked(now time.Time) {
	cutoff := now.Add(-l.win())
	for k, list := range l.fails {
		fresh := list[:0]
		for _, t := range list {
			if t.After(cutoff) {
				fresh = append(fresh, t)
			}
		}
		if len(fresh) == 0 {
			delete(l.fails, k)
		} else {
			l.fails[k] = fresh
		}
	}
}

func (l *ipLimiter) blocked(ip string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := time.Now()
	cutoff := now.Add(-l.win())
	fresh := l.fails[ip][:0]
	for _, t := range l.fails[ip] {
		if t.After(cutoff) {
			fresh = append(fresh, t)
		}
	}
	if len(fresh) == 0 {
		delete(l.fails, ip)
		return false
	}
	l.fails[ip] = fresh
	return len(fresh) >= l.max()
}

func (l *ipLimiter) fail(ip string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := time.Now()
	if len(l.fails) >= maxLimiterKeys {
		l.pruneLocked(now)
	}
	l.fails[ip] = append(l.fails[ip], now)
}

func (l *ipLimiter) clear(ip string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	delete(l.fails, ip)
}

// Persistent per-username exponential backoff stored in SQLite (survives restarts):
// 5 fails -> 30s, 10 fails -> 5m, 20 fails -> 1h.
func userBackoffDuration(failCount int) time.Duration {
	switch {
	case failCount >= 20:
		return 1 * time.Hour
	case failCount >= 10:
		return 5 * time.Minute
	case failCount >= 5:
		return 30 * time.Second
	default:
		return 0
	}
}

func isKeyLocked(key string) bool {
	if db == nil {
		return false
	}
	dbLock.RLock()
	defer dbLock.RUnlock()
	var lockedUntil int64
	if err := db.QueryRow(`SELECT locked_until FROM login_throttle WHERE key = ?`, key).Scan(&lockedUntil); err != nil {
		return false
	}
	return time.Now().Unix() < lockedUntil
}

func recordKeyFailure(key string) {
	if db == nil {
		return
	}
	now := time.Now()
	dbLock.Lock()
	defer dbLock.Unlock()

	var failCount int
	var lastFail int64
	err := db.QueryRow(`SELECT fail_count, last_fail FROM login_throttle WHERE key = ?`, key).Scan(&failCount, &lastFail)
	if err != nil || now.Unix()-lastFail > int64((2*time.Hour).Seconds()) {
		failCount = 1
	} else {
		failCount++
	}
	var lockedUntil int64
	if d := userBackoffDuration(failCount); d > 0 {
		lockedUntil = now.Add(d).Unix()
	}
	_, _ = db.Exec(`
		INSERT INTO login_throttle (key, fail_count, last_fail, locked_until)
		VALUES (?, ?, ?, ?)
		ON CONFLICT(key) DO UPDATE SET fail_count = excluded.fail_count, last_fail = excluded.last_fail, locked_until = excluded.locked_until
	`, key, failCount, now.Unix(), lockedUntil)
	// Expire old entries to bound DB growth
	_, _ = db.Exec(`DELETE FROM login_throttle WHERE last_fail < ?`, now.Add(-24*time.Hour).Unix())
}

func clearKeyThrottle(key string) {
	if db == nil {
		return
	}
	dbLock.Lock()
	defer dbLock.Unlock()
	_, _ = db.Exec(`DELETE FROM login_throttle WHERE key = ?`, key)
}

func clientIP(r *http.Request) string {
	if cf := strings.TrimSpace(r.Header.Get("Cf-Connecting-Ip")); cf != "" {
		return cf
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err == nil {
		return host
	}
	return r.RemoteAddr
}

func isHTTPSRequest(r *http.Request) bool {
	return r.TLS != nil || strings.EqualFold(r.Header.Get("X-Forwarded-Proto"), "https")
}

// SignAccessToken creates a short-lived (<= 1h) HS256 JWT bound to the user's live token_version.
func SignAccessToken(user *User) (string, time.Time, error) {
	exp := time.Now().Add(AccessTokenTTL)
	token := jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.MapClaims{
		"username": user.Username,
		"role":     user.Role,
		"tv":       user.TokenVersion,
		"exp":      exp.Unix(),
	})
	signed, err := token.SignedString(middleware.JwtSecret)
	return signed, exp, err
}

// SetSessionCookies sets HttpOnly SameSite=Lax cookies for web browsers.
func SetSessionCookies(w http.ResponseWriter, r *http.Request, accessToken string, accessExp time.Time, refreshToken string, refreshExp time.Time) {
	secure := isHTTPSRequest(r)
	http.SetCookie(w, &http.Cookie{
		Name:     middleware.AccessCookieName,
		Value:    accessToken,
		Path:     "/",
		Expires:  accessExp,
		HttpOnly: true,
		Secure:   secure,
		SameSite: http.SameSiteLaxMode,
	})
	if refreshToken != "" {
		http.SetCookie(w, &http.Cookie{
			Name:     middleware.RefreshCookieName,
			Value:    refreshToken,
			Path:     "/api/v1/auth",
			Expires:  refreshExp,
			HttpOnly: true,
			Secure:   secure,
			SameSite: http.SameSiteLaxMode,
		})
	}
}

func clearSessionCookies(w http.ResponseWriter, r *http.Request) {
	secure := isHTTPSRequest(r)
	http.SetCookie(w, &http.Cookie{
		Name:     middleware.AccessCookieName,
		Value:    "",
		Path:     "/",
		MaxAge:   -1,
		HttpOnly: true,
		Secure:   secure,
		SameSite: http.SameSiteLaxMode,
	})
	http.SetCookie(w, &http.Cookie{
		Name:     middleware.RefreshCookieName,
		Value:    "",
		Path:     "/api/v1/auth",
		MaxAge:   -1,
		HttpOnly: true,
		Secure:   secure,
		SameSite: http.SameSiteLaxMode,
	})
}

func HandleLogin(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}

	ip := clientIP(r)
	// Brute-force protection applies to ALL peers (loopback, LAN, tailnet, and public).
	if loginLimiter.blocked(ip) || isKeyLocked("ip:"+ip) {
		http.Error(w, "Too many login attempts, try again later", http.StatusTooManyRequests)
		return
	}

	var req LoginRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, "Invalid request", http.StatusBadRequest)
		return
	}
	userKey := "user:" + strings.ToLower(strings.TrimSpace(req.Username))
	if req.Username != "" && isKeyLocked(userKey) {
		http.Error(w, "Too many login attempts, try again later", http.StatusTooManyRequests)
		return
	}

	user, authenticated := AuthenticateUser(req.Username, req.Password)

	w.Header().Set("Content-Type", "application/json")
	if !authenticated {
		loginLimiter.fail(ip)
		recordKeyFailure("ip:" + ip)
		if req.Username != "" {
			recordKeyFailure(userKey)
		}
		RecordLoginAudit(req.Username, ip, false, "invalid_credentials")
		json.NewEncoder(w).Encode(map[string]interface{}{
			"authenticated": false,
		})
		return
	}
	loginLimiter.clear(ip)
	clearKeyThrottle("ip:" + ip)
	clearKeyThrottle(userKey)

	accessToken, accessExp, err := SignAccessToken(user)
	if err != nil {
		http.Error(w, "Failed to generate token", http.StatusInternalServerError)
		return
	}

	refreshToken, refreshExp, err := IssueRefreshToken(user.Username)
	if err != nil {
		http.Error(w, "Failed to generate session", http.StatusInternalServerError)
		return
	}

	SetSessionCookies(w, r, accessToken, accessExp, refreshToken, refreshExp)
	RecordUserActivity(user.Username, r)
	RecordLoginAudit(user.Username, ip, true, "password")

	user.PasswordHash = ""
	json.NewEncoder(w).Encode(map[string]interface{}{
		"authenticated":        true,
		"token":                accessToken,
		"refresh_token":        refreshToken,
		"expires_at":           accessExp.Unix(),
		"role":                 user.Role,
		"must_change_password": user.MustChangePassword,
		"user":                 user,
	})
}

// HandleRefresh rotates a 30-day refresh token and issues a fresh 1-hour access token.
func HandleRefresh(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}

	var raw string
	if c, err := r.Cookie(middleware.RefreshCookieName); err == nil && c.Value != "" {
		raw = c.Value
	}
	if raw == "" {
		var req struct {
			RefreshToken string `json:"refresh_token"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err == nil {
			raw = strings.TrimSpace(req.RefreshToken)
		}
	}
	if raw == "" {
		http.Error(w, "Missing refresh token", http.StatusUnauthorized)
		return
	}

	user, newRefresh, newRefreshExp, err := RotateRefreshToken(raw)
	if err != nil {
		clearSessionCookies(w, r)
		http.Error(w, "Invalid or expired refresh token", http.StatusUnauthorized)
		return
	}

	accessToken, accessExp, err := SignAccessToken(user)
	if err != nil {
		http.Error(w, "Failed to generate token", http.StatusInternalServerError)
		return
	}

	SetSessionCookies(w, r, accessToken, accessExp, newRefresh, newRefreshExp)
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]interface{}{
		"authenticated": true,
		"token":         accessToken,
		"refresh_token": newRefresh,
		"expires_at":    accessExp.Unix(),
		"user":          user,
	})
}

// HandleLogout revokes all active access/refresh sessions for the authenticated user
// and clears HttpOnly browser cookies.
func HandleLogout(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}

	if c, err := r.Cookie(middleware.RefreshCookieName); err == nil && c.Value != "" {
		RevokeRefreshToken(c.Value)
	}
	var req struct {
		RefreshToken string `json:"refresh_token"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err == nil && req.RefreshToken != "" {
		RevokeRefreshToken(req.RefreshToken)
	}

	if claims, ok := middleware.ValidateToken(middleware.ExtractAuthHeader(r)); ok {
		_ = BumpTokenVersion(claims.Username)
	}

	clearSessionCookies(w, r)
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]interface{}{"success": true})
}

// HandlePublicProfiles returns minimal non-sensitive profile info for the login switcher.
// Email, role, status, and wildcard CORS are intentionally excluded.
func HandlePublicProfiles(w http.ResponseWriter, r *http.Request) {
	ip := clientIP(r)
	if profilesLimiter.blocked(ip) {
		http.Error(w, "Too many requests", http.StatusTooManyRequests)
		return
	}
	profilesLimiter.fail(ip)

	w.Header().Set("Content-Type", "application/json")

	users := GetUsers()
	type PublicProfile struct {
		ID          string `json:"id"`
		Username    string `json:"username"`
		AvatarAsset string `json:"avatar_asset"`
		DisplayName string `json:"display_name"`
	}

	profiles := make([]PublicProfile, 0, len(users))
	for _, u := range users {
		profiles = append(profiles, PublicProfile{
			ID:          u.ID,
			Username:    u.Username,
			AvatarAsset: u.AvatarAsset,
			DisplayName: u.DisplayName,
		})
	}

	json.NewEncoder(w).Encode(profiles)
}

func HandleLoginAudit(w http.ResponseWriter, r *http.Request) {
	role, _ := r.Context().Value(middleware.RoleContextKey).(string)
	if role != "ADMIN" {
		http.Error(w, "Admin privileges required", http.StatusForbidden)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(GetRecentLoginAudit(100))
}

func HandleUsers(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")

	// Account management is an admin-only operation
	role, _ := r.Context().Value(middleware.RoleContextKey).(string)
	if role != "ADMIN" {
		http.Error(w, "Admin privileges required", http.StatusForbidden)
		return
	}

	if r.Method == http.MethodGet {
		users := GetUsers()
		json.NewEncoder(w).Encode(users)
		return
	}

	if r.Method == http.MethodPost {
		var req struct {
			Username    string `json:"username"`
			Password    string `json:"password"`
			Role        string `json:"role"`
			Email       string `json:"email"`
			DisplayName string `json:"display_name"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, "Invalid request", http.StatusBadRequest)
			return
		}

		if req.Role == "" {
			req.Role = "USER"
		}

		newUser, err := CreateUser(req.Username, req.Password, req.Role)
		if err != nil {
			if errors.Is(err, os.ErrInvalid) {
				http.Error(w, err.Error(), http.StatusBadRequest)
				return
			}
			http.Error(w, err.Error(), http.StatusConflict)
			return
		}
		if req.Email != "" || req.DisplayName != "" {
			_, _ = UpdateUser(req.Username, req.Role, req.DisplayName, req.Email, "Active", "")
			newUser.Email = req.Email
			if req.DisplayName != "" {
				newUser.DisplayName = req.DisplayName
			}
		}
		newUser.PasswordHash = ""
		json.NewEncoder(w).Encode(newUser)
		return
	}

	if r.Method == http.MethodDelete {
		username := r.URL.Query().Get("username")
		if username == "" {
			var req struct {
				Username string `json:"username"`
			}
			_ = json.NewDecoder(r.Body).Decode(&req)
			username = req.Username
		}
		if username == "" {
			http.Error(w, "Missing username parameter", http.StatusBadRequest)
			return
		}
		if username == "panospds" {
			http.Error(w, "Cannot delete root administrator", http.StatusBadRequest)
			return
		}

		currentAdmin, _ := r.Context().Value(middleware.UserContextKey).(string)
		if username == currentAdmin {
			http.Error(w, "Cannot delete yourself while logged in", http.StatusBadRequest)
			return
		}

		err := DeleteUser(username)
		if err != nil {
			http.Error(w, "Failed to delete user", http.StatusInternalServerError)
			return
		}

		json.NewEncoder(w).Encode(map[string]any{"success": true, "deleted": username})
		return
	}

	if r.Method == http.MethodPatch || r.Method == http.MethodPut {
		var req struct {
			Username    string `json:"username"`
			Role        string `json:"role"`
			DisplayName string `json:"display_name"`
			Email       string `json:"email"`
			Status      string `json:"status"`
			Password    string `json:"password"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.Username == "" {
			http.Error(w, "Invalid request", http.StatusBadRequest)
			return
		}

		updatedUser, err := UpdateUser(req.Username, req.Role, req.DisplayName, req.Email, req.Status, req.Password)
		if err != nil {
			if errors.Is(err, os.ErrInvalid) {
				http.Error(w, err.Error(), http.StatusBadRequest)
				return
			}
			if errors.Is(err, os.ErrNotExist) {
				http.Error(w, "User not found", http.StatusNotFound)
				return
			}
			http.Error(w, "Failed to update user", http.StatusInternalServerError)
			return
		}
		json.NewEncoder(w).Encode(updatedUser)
		return
	}

	http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
}

func HandleProfile(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPut {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}

	// Identity comes from the validated session, never from the request body.
	username, _ := r.Context().Value(middleware.UserContextKey).(string)

	var req struct {
		NewUsername string `json:"new_username"`
		DisplayName string `json:"display_name"`
		Status      string `json:"status"`
		AvatarAsset string `json:"avatar_asset"`
		Frame       string `json:"frame"`
		NameStyle   string `json:"name_style"`
	}

	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, "Invalid request", http.StatusBadRequest)
		return
	}

	updatedUser, err := UpdateProfile(username, req.NewUsername, req.DisplayName, req.Status, req.AvatarAsset, req.Frame, req.NameStyle)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}

	RecordUserActivity(updatedUser.Username, r)

	var newToken string
	if updatedUser.Username != username {
		var accessExp time.Time
		newToken, accessExp, _ = SignAccessToken(updatedUser)
		refreshToken, refreshExp, _ := IssueRefreshToken(updatedUser.Username)
		SetSessionCookies(w, r, newToken, accessExp, refreshToken, refreshExp)
	}

	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]interface{}{
		"success": true,
		"user":    updatedUser,
		"token":   newToken,
	})
}

func HandleOnlineUsers(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(GetOnlineUsers())
}

func HandleHeartbeat(w http.ResponseWriter, r *http.Request) {
	username, _ := r.Context().Value(middleware.UserContextKey).(string)
	if username != "" {
		RecordUserActivity(username, r)
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]interface{}{"status": "ok"})
}

func HandlePassword(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}

	username, _ := r.Context().Value(middleware.UserContextKey).(string)

	var req struct {
		OldPassword string `json:"old_password"`
		NewPassword string `json:"new_password"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, "Invalid request", http.StatusBadRequest)
		return
	}

	if err := ChangePassword(username, req.OldPassword, req.NewPassword); err != nil {
		if errors.Is(err, os.ErrInvalid) {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		http.Error(w, "Password change denied", http.StatusForbidden)
		return
	}

	// Re-issue a fresh session bound to the bumped token_version for the caller
	// while all other old sessions remain revoked.
	user, exists := GetUserByUsername(username)
	var newToken string
	var newRefresh string
	if exists {
		var accessExp, refreshExp time.Time
		newToken, accessExp, _ = SignAccessToken(user)
		newRefresh, refreshExp, _ = IssueRefreshToken(user.Username)
		SetSessionCookies(w, r, newToken, accessExp, newRefresh, refreshExp)
	}

	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]interface{}{
		"success":       true,
		"token":         newToken,
		"refresh_token": newRefresh,
	})
}

func HandleLock(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]interface{}{
		"locked": true,
	})
}

func HandleNotifications(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(GetNotifications())
}

func HandleMe(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/json")
	username, ok := r.Context().Value(middleware.UserContextKey).(string)
	if !ok || username == "" {
		http.Error(w, "Unauthorized", http.StatusUnauthorized)
		return
	}

	user, exists := GetUserByUsername(username)
	if !exists {
		http.Error(w, "User not found", http.StatusNotFound)
		return
	}

	RecordUserActivity(username, r)

	json.NewEncoder(w).Encode(map[string]interface{}{
		"authenticated": true,
		"user":          user,
	})
}

// isTrustedPeer: registration is invite-only. Only loopback, LAN and tailnet
// (CGNAT 100.64.0.0/10) peers may self-register. Requests that arrive through
// the public Cloudflare tunnel carry Cf-Connecting-Ip and are always denied.
func isTrustedPeer(r *http.Request) bool {
	if r.Header.Get("Cf-Connecting-Ip") != "" {
		return false
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	ip := net.ParseIP(host)
	if ip == nil {
		return false
	}
	return ip.IsLoopback() ||
		ip.IsPrivate() ||
		ip.IsLinkLocalUnicast() ||
		(ip.To4() != nil && ip.To4()[0] == 100 && ip.To4()[1]&0xC0 == 0x40) // 100.64.0.0/10
}

func HandleRegister(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
		return
	}

	if !isTrustedPeer(r) {
		http.Error(w, "Registration is invite-only (admin creates accounts)", http.StatusForbidden)
		return
	}

	ip := clientIP(r)
	if loginLimiter.blocked(ip) || isKeyLocked("ip:"+ip) {
		http.Error(w, "Too many attempts, try again later", http.StatusTooManyRequests)
		return
	}

	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
		Role     string `json:"role"`
	}

	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, "Invalid request", http.StatusBadRequest)
		return
	}

	// Self-registration can never escalate to ADMIN: the role is forced to USER
	// regardless of what the client sends. Admin accounts are created by an
	// existing admin via /api/v1/auth/users.
	newUser, err := CreateUser(req.Username, req.Password, "USER")
	if err != nil {
		loginLimiter.fail(ip)
		recordKeyFailure("ip:" + ip)
		if errors.Is(err, os.ErrInvalid) {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		http.Error(w, "User already exists or invalid data", http.StatusConflict)
		return
	}

	newUser.PasswordHash = ""
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(map[string]interface{}{
		"success": true,
		"user":    newUser,
	})
}
