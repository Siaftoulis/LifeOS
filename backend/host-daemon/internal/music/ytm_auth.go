package music

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha1"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"strconv"
	"strings"
	"time"

	"lifeos/host-daemon/internal/auth/middleware"
)

const (
	ytmOrigin                = "https://music.youtube.com"
	cfgYtmCookieEnc          = "ytm_cookie_enc"
	cfgYtmAuthUser           = "ytm_auth_user"
	cfgYtmSyncEnabled        = "ytm_sync_enabled"
	cfgYtmHistoryPushEnabled = "ytm_history_push_enabled"
	cfgYtmAccountLabel       = "ytm_account_label"
	cfgYtmAuthState          = "ytm_auth_state" // "valid" | "expired" | ""
	cfgYtmLastSyncAt         = "ytm_last_sync_at"
	cfgYtmLastError          = "ytm_last_error"
	cfgYtmSyncStats          = "ytm_sync_stats"
)

// YtmCredentials holds the decrypted YouTube Music browser session in memory only.
type YtmCredentials struct {
	Cookie   string
	SAPISID  string
	AuthUser string
}

func ytmAESKey() []byte {
	h := sha256.New()
	_, _ = h.Write([]byte("lifeos-ytm-cookie-v1:"))
	_, _ = h.Write(middleware.JwtSecret)
	return h.Sum(nil)
}

// encryptYtmSecret encrypts a raw cookie string with AES-256-GCM so credentials
// are never stored in plaintext inside media.db.
func encryptYtmSecret(plaintext string) (string, error) {
	if plaintext == "" {
		return "", nil
	}
	block, err := aes.NewCipher(ytmAESKey())
	if err != nil {
		return "", err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return "", err
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err := io.ReadFull(rand.Reader, nonce); err != nil {
		return "", err
	}
	sealed := gcm.Seal(nonce, nonce, []byte(plaintext), nil)
	return "v1:" + base64.StdEncoding.EncodeToString(sealed), nil
}

func decryptYtmSecret(encoded string) (string, error) {
	encoded = strings.TrimSpace(encoded)
	if encoded == "" {
		return "", nil
	}
	if !strings.HasPrefix(encoded, "v1:") {
		return "", fmt.Errorf("unsupported encrypted secret format")
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(encoded, "v1:"))
	if err != nil {
		return "", err
	}
	block, err := aes.NewCipher(ytmAESKey())
	if err != nil {
		return "", err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return "", err
	}
	ns := gcm.NonceSize()
	if len(raw) < ns {
		return "", fmt.Errorf("ciphertext truncated")
	}
	plain, err := gcm.Open(nil, raw[:ns], raw[ns:], nil)
	if err != nil {
		return "", err
	}
	return string(plain), nil
}

// parseYtmCookieInput accepts either a raw HTTP Cookie header string, a multi-line
// DevTools request-headers paste, or a ytmusicapi JSON object (`{"Cookie": "..."}`).
func parseYtmCookieInput(rawInput string) (cookieHeader string, authUser string, err error) {
	trimmed := strings.TrimSpace(rawInput)
	if trimmed == "" {
		return "", "0", fmt.Errorf("empty cookie input")
	}
	authUser = "0"

	// 1. JSON format (e.g. ytmusicapi browser.json / headers_auth.json)
	if strings.HasPrefix(trimmed, "{") {
		var obj map[string]any
		if jErr := json.Unmarshal([]byte(trimmed), &obj); jErr == nil {
			for k, v := range obj {
				kl := strings.ToLower(strings.TrimSpace(k))
				vs, _ := v.(string)
				if kl == "cookie" && strings.TrimSpace(vs) != "" {
					cookieHeader = strings.TrimSpace(vs)
				} else if kl == "x-goog-authuser" && strings.TrimSpace(vs) != "" {
					authUser = strings.TrimSpace(vs)
				}
			}
		}
	}

	// 2. Multi-line HTTP headers paste (copy from browser DevTools)
	if cookieHeader == "" && strings.Contains(trimmed, "\n") {
		for _, line := range strings.Split(trimmed, "\n") {
			l := strings.TrimSpace(line)
			lower := strings.ToLower(l)
			if strings.HasPrefix(lower, "cookie:") {
				cookieHeader = strings.TrimSpace(l[len("cookie:"):])
			} else if strings.HasPrefix(lower, "x-goog-authuser:") {
				val := strings.TrimSpace(l[len("x-goog-authuser:"):])
				if val != "" {
					authUser = val
				}
			}
		}
	}

	// 3. Raw single-line Cookie value (strip optional leading "Cookie:")
	if cookieHeader == "" {
		if strings.HasPrefix(strings.ToLower(trimmed), "cookie:") {
			cookieHeader = strings.TrimSpace(trimmed[len("cookie:"):])
		} else {
			cookieHeader = trimmed
		}
	}

	// Sanitize line breaks to avoid header injection.
	cookieHeader = strings.ReplaceAll(cookieHeader, "\r", "")
	cookieHeader = strings.ReplaceAll(cookieHeader, "\n", "")
	cookieHeader = strings.TrimSpace(cookieHeader)

	sapisid := extractSAPISID(cookieHeader)
	if sapisid == "" {
		return "", authUser, fmt.Errorf("SAPISID / __Secure-3PAPISID cookie not found — copy the Cookie header while logged in to music.youtube.com")
	}
	return cookieHeader, authUser, nil
}

// extractSAPISID locates SAPISID or __Secure-3PAPISID inside a Cookie header.
func extractSAPISID(cookieHeader string) string {
	var fallback string
	for _, part := range strings.Split(cookieHeader, ";") {
		kv := strings.SplitN(strings.TrimSpace(part), "=", 2)
		if len(kv) != 2 {
			continue
		}
		name := strings.TrimSpace(kv[0])
		val := strings.TrimSpace(kv[1])
		if val == "" {
			continue
		}
		switch name {
		case "__Secure-3PAPISID":
			return val
		case "SAPISID":
			if fallback == "" {
				fallback = val
			}
		}
	}
	return fallback
}

// buildSAPISIDHash computes the YouTube Music InnerTube Authorization header:
// `SAPISIDHASH <unix_ts>_<sha1(ts + " " + sapisid + " " + origin)>`.
func buildSAPISIDHash(sapisid, origin string, now time.Time) string {
	ts := strconv.FormatInt(now.Unix(), 10)
	h := sha1.Sum([]byte(ts + " " + sapisid + " " + origin))
	return fmt.Sprintf("SAPISIDHASH %s_%x", ts, h)
}

func saveYtmCredentials(cookieHeader, authUser, accountLabel string) error {
	enc, err := encryptYtmSecret(cookieHeader)
	if err != nil {
		return err
	}
	if authUser == "" {
		authUser = "0"
	}
	if err := SetMusicConfig(cfgYtmCookieEnc, enc); err != nil {
		return err
	}
	_ = SetMusicConfig(cfgYtmAuthUser, authUser)
	_ = SetMusicConfig(cfgYtmAuthState, "valid")
	_ = SetMusicConfig(cfgYtmLastError, "")
	if accountLabel != "" {
		_ = SetMusicConfig(cfgYtmAccountLabel, accountLabel)
	}
	if GetMusicConfig(cfgYtmSyncEnabled) == "" {
		_ = SetMusicConfig(cfgYtmSyncEnabled, "true")
	}
	if GetMusicConfig(cfgYtmHistoryPushEnabled) == "" {
		_ = SetMusicConfig(cfgYtmHistoryPushEnabled, "true")
	}
	return nil
}

func clearYtmCredentials() {
	_ = SetMusicConfig(cfgYtmCookieEnc, "")
	_ = SetMusicConfig(cfgYtmAuthState, "")
	_ = SetMusicConfig(cfgYtmAccountLabel, "")
	_ = SetMusicConfig(cfgYtmLastError, "")
	_ = SetMusicConfig(cfgYtmSyncEnabled, "false")
	if DB != nil {
		_, _ = DB.Exec("DELETE FROM ytm_sync_outbox")
	}
}

func loadYtmCredentials() (YtmCredentials, bool) {
	enc := GetMusicConfig(cfgYtmCookieEnc)
	if enc == "" {
		return YtmCredentials{}, false
	}
	raw, err := decryptYtmSecret(enc)
	if err != nil || raw == "" {
		return YtmCredentials{}, false
	}
	sapisid := extractSAPISID(raw)
	if sapisid == "" {
		return YtmCredentials{}, false
	}
	authUser := GetMusicConfig(cfgYtmAuthUser)
	if authUser == "" {
		authUser = "0"
	}
	return YtmCredentials{
		Cookie:   raw,
		SAPISID:  sapisid,
		AuthUser: authUser,
	}, true
}

func isYtmSyncActive() bool {
	if GetMusicConfig(cfgYtmSyncEnabled) != "true" {
		return false
	}
	if GetMusicConfig(cfgYtmAuthState) == "expired" {
		return false
	}
	_, ok := loadYtmCredentials()
	return ok
}

func isYtmHistoryPushActive() bool {
	return isYtmSyncActive() && GetMusicConfig(cfgYtmHistoryPushEnabled) != "false"
}

// BuildSAPISIDHash exposes the SAPISIDHASH signer so both YouTube and
// YouTube Music reuse the exact same Google session cookie store.
func BuildSAPISIDHash(sapisid, origin string, now time.Time) string {
	return buildSAPISIDHash(sapisid, origin, now)
}

// GetGoogleAccountSession returns the decrypted shared Google session stored in
// music_config (AES-256-GCM) without exposing raw credentials over HTTP.
func GetGoogleAccountSession() (cookie, sapisid, authUser, accountLabel string, authValid, ok bool) {
	creds, loaded := loadYtmCredentials()
	label := GetMusicConfig(cfgYtmAccountLabel)
	state := GetMusicConfig(cfgYtmAuthState)
	if !loaded {
		return "", "", "0", label, false, false
	}
	return creds.Cookie, creds.SAPISID, creds.AuthUser, label, state != "expired", true
}

// MarkGoogleAccountExpired records that Google rejected the shared session cookies.
func MarkGoogleAccountExpired(errMsg string) {
	_ = SetMusicConfig(cfgYtmAuthState, "expired")
	if strings.TrimSpace(errMsg) != "" {
		_ = SetMusicConfig(cfgYtmLastError, strings.TrimSpace(errMsg))
	}
}
