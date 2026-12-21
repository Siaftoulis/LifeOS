package auth

import (
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"strings"
	"time"

	"golang.org/x/crypto/bcrypt"
)

// dummyBcryptHash is compared against when a username does not exist so failed
// logins take roughly the same time regardless of account existence.
var dummyBcryptHash, _ = bcrypt.GenerateFromPassword([]byte("not-a-real-lifeos-password-placeholder"), BcryptCost)

func AuthenticateUser(username, password string) (*User, bool) {
	dbLock.RLock()
	defer dbLock.RUnlock()

	var u User
	var email sql.NullString
	var frame sql.NullString
	var nameStyle sql.NullString
	var mustChange int
	err := db.QueryRow(`
		SELECT id, username, COALESCE(email, ''), password_hash, role, avatar_asset, COALESCE(frame, 'none'), display_name, status, COALESCE(name_style, 'default'), COALESCE(token_version, 0), COALESCE(must_change_password, 0), created_at
		FROM users WHERE username = ?
	`, username).Scan(&u.ID, &u.Username, &email, &u.PasswordHash, &u.Role, &u.AvatarAsset, &frame, &u.DisplayName, &u.Status, &nameStyle, &u.TokenVersion, &mustChange, &u.CreatedAt)

	if err != nil {
		_ = bcrypt.CompareHashAndPassword(dummyBcryptHash, []byte(password))
		return nil, false
	}
	u.Email = email.String
	u.Frame = frame.String
	u.NameStyle = nameStyle.String
	u.MustChangePassword = mustChange == 1

	if err := bcrypt.CompareHashAndPassword([]byte(u.PasswordHash), []byte(password)); err != nil {
		return nil, false
	}

	return &u, true
}

// GetUserAuthState returns the live DB state used by JWT middleware on every request.
func GetUserAuthState(username string) (role string, tokenVersion int, mustChangePassword bool, exists bool) {
	dbLock.RLock()
	defer dbLock.RUnlock()

	var mustChange int
	err := db.QueryRow(`
		SELECT role, COALESCE(token_version, 0), COALESCE(must_change_password, 0)
		FROM users WHERE username = ?
	`, username).Scan(&role, &tokenVersion, &mustChange)
	if err != nil {
		return "", 0, false, false
	}
	return role, tokenVersion, mustChange == 1, true
}

func CreateUser(username, password, role string) (*User, error) {
	username = strings.TrimSpace(username)
	if username == "" {
		return nil, errors.New("username is required")
	}
	if err := ValidatePassword(password, username); err != nil {
		return nil, fmt.Errorf("%w: %s", os.ErrInvalid, err.Error())
	}

	dbLock.Lock()
	defer dbLock.Unlock()

	var count int
	_ = db.QueryRow("SELECT COUNT(*) FROM users WHERE username = ?", username).Scan(&count)
	if count > 0 {
		return nil, os.ErrExist
	}

	hash, err := HashPassword(password)
	if err != nil {
		return nil, err
	}

	newUser := User{
		ID:           "u-" + time.Now().Format("20060102150405"),
		Username:     username,
		Email:        "",
		PasswordHash: hash,
		Role:         role,
		AvatarAsset:  "",
		Frame:        "none",
		DisplayName:  username,
		Status:       "Available",
		NameStyle:    "default",
		TokenVersion: 0,
		CreatedAt:    time.Now().Unix(),
	}

	_, err = db.Exec(`
		INSERT INTO users (id, username, email, password_hash, role, avatar_asset, frame, display_name, status, name_style, token_version, must_change_password, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	`, newUser.ID, newUser.Username, newUser.Email, newUser.PasswordHash, newUser.Role, newUser.AvatarAsset, newUser.Frame, newUser.DisplayName, newUser.Status, newUser.NameStyle, 0, 0, newUser.CreatedAt)

	if err != nil {
		return nil, err
	}

	return &newUser, nil
}

func GetUsers() []User {
	dbLock.RLock()
	defer dbLock.RUnlock()

	rows, err := db.Query(`
		SELECT id, username, COALESCE(email, ''), role, avatar_asset, COALESCE(frame, 'none'), display_name, status, COALESCE(name_style, 'default'), COALESCE(token_version, 0), COALESCE(must_change_password, 0), created_at
		FROM users
	`)
	if err != nil {
		return nil
	}
	defer rows.Close()

	var list []User
	for rows.Next() {
		var u User
		var email sql.NullString
		var frame sql.NullString
		var nameStyle sql.NullString
		var mustChange int
		if err := rows.Scan(&u.ID, &u.Username, &email, &u.Role, &u.AvatarAsset, &frame, &u.DisplayName, &u.Status, &nameStyle, &u.TokenVersion, &mustChange, &u.CreatedAt); err == nil {
			u.Email = email.String
			u.Frame = frame.String
			u.NameStyle = nameStyle.String
			u.MustChangePassword = mustChange == 1
			list = append(list, u)
		}
	}
	return list
}

func GetUserByUsername(username string) (*User, bool) {
	dbLock.RLock()
	defer dbLock.RUnlock()

	var u User
	var email sql.NullString
	var frame sql.NullString
	var nameStyle sql.NullString
	var mustChange int
	err := db.QueryRow(`
		SELECT id, username, COALESCE(email, ''), role, avatar_asset, COALESCE(frame, 'none'), display_name, status, COALESCE(name_style, 'default'), COALESCE(token_version, 0), COALESCE(must_change_password, 0), created_at
		FROM users WHERE username = ?
	`, username).Scan(&u.ID, &u.Username, &email, &u.Role, &u.AvatarAsset, &frame, &u.DisplayName, &u.Status, &nameStyle, &u.TokenVersion, &mustChange, &u.CreatedAt)

	if err != nil {
		return nil, false
	}
	u.Email = email.String
	u.Frame = frame.String
	u.NameStyle = nameStyle.String
	u.MustChangePassword = mustChange == 1
	return &u, true
}

func GetUserByEmail(email string) (*User, bool) {
	if email == "" {
		return nil, false
	}
	dbLock.RLock()
	defer dbLock.RUnlock()

	var u User
	var userEmail sql.NullString
	var frame sql.NullString
	var nameStyle sql.NullString
	var mustChange int
	err := db.QueryRow(`
		SELECT id, username, COALESCE(email, ''), role, avatar_asset, COALESCE(frame, 'none'), display_name, status, COALESCE(name_style, 'default'), COALESCE(token_version, 0), COALESCE(must_change_password, 0), created_at
		FROM users WHERE LOWER(email) = LOWER(?)
	`, email).Scan(&u.ID, &u.Username, &userEmail, &u.Role, &u.AvatarAsset, &frame, &u.DisplayName, &u.Status, &nameStyle, &u.TokenVersion, &mustChange, &u.CreatedAt)

	if err != nil {
		return nil, false
	}
	u.Email = userEmail.String
	u.Frame = frame.String
	u.NameStyle = nameStyle.String
	u.MustChangePassword = mustChange == 1
	return &u, true
}

func AutoProvisionOAuthUser(provider, externalID, displayName string) (*User, error) {
	dbLock.Lock()
	defer dbLock.Unlock()

	var username string
	var email string
	if provider == "google" {
		email = strings.ToLower(externalID)
		parts := strings.Split(email, "@")
		username = parts[0]
	} else {
		username = strings.ToLower(externalID)
		email = ""
	}

	var existing User
	var exEmail sql.NullString
	var frame sql.NullString
	var nameStyle sql.NullString
	var mustChange int
	err := db.QueryRow(`
		SELECT id, username, COALESCE(email, ''), role, avatar_asset, COALESCE(frame, 'none'), display_name, status, COALESCE(name_style, 'default'), COALESCE(token_version, 0), COALESCE(must_change_password, 0), created_at
		FROM users WHERE username = ?
	`, username).Scan(&existing.ID, &existing.Username, &exEmail, &existing.Role, &existing.AvatarAsset, &frame, &existing.DisplayName, &existing.Status, &nameStyle, &existing.TokenVersion, &mustChange, &existing.CreatedAt)
	if err == nil {
		existing.Email = exEmail.String
		existing.Frame = frame.String
		existing.NameStyle = nameStyle.String
		existing.MustChangePassword = mustChange == 1
		if email != "" && existing.Email == "" {
			_, _ = db.Exec("UPDATE users SET email = ? WHERE id = ?", email, existing.ID)
			existing.Email = email
		}
		return &existing, nil
	}

	if displayName == "" {
		displayName = username
	}

	newUser := User{
		ID:          "u-" + time.Now().Format("20060102150405"),
		Username:    username,
		Email:       email,
		Role:        "USER",
		AvatarAsset: "",
		Frame:       "none",
		DisplayName: displayName,
		Status:      "Connected via " + strings.ToUpper(provider),
		NameStyle:   "default",
		CreatedAt:   time.Now().Unix(),
	}

	_, err = db.Exec(`
		INSERT INTO users (id, username, email, password_hash, role, avatar_asset, frame, display_name, status, name_style, token_version, must_change_password, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	`, newUser.ID, newUser.Username, newUser.Email, "", newUser.Role, newUser.AvatarAsset, newUser.Frame, newUser.DisplayName, newUser.Status, newUser.NameStyle, 0, 0, newUser.CreatedAt)
	if err != nil {
		return nil, err
	}

	return &newUser, nil
}

func UpdateProfile(currentUsername, newUsername, displayName, status, avatar, frame, nameStyle string) (*User, error) {
	dbLock.Lock()
	defer dbLock.Unlock()

	targetUsername := currentUsername
	if newUsername != "" && newUsername != currentUsername {
		newUsername = strings.TrimSpace(newUsername)
		var count int
		_ = db.QueryRow("SELECT COUNT(*) FROM users WHERE username = ? AND username != ?", newUsername, currentUsername).Scan(&count)
		if count > 0 {
			return nil, fmt.Errorf("username '%s' is already taken", newUsername)
		}
		targetUsername = newUsername
	}

	if frame == "" {
		frame = "none"
	}
	if nameStyle == "" {
		nameStyle = "default"
	}

	_, err := db.Exec(`
		UPDATE users 
		SET username = ?, display_name = ?, status = ?, avatar_asset = ?, frame = ?, name_style = ?
		WHERE username = ?
	`, targetUsername, displayName, status, avatar, frame, nameStyle, currentUsername)

	if err != nil {
		return nil, err
	}

	var u User
	var email sql.NullString
	var f sql.NullString
	var ns sql.NullString
	var mustChange int
	err = db.QueryRow(`
		SELECT id, username, COALESCE(email, ''), role, avatar_asset, COALESCE(frame, 'none'), display_name, status, COALESCE(name_style, 'default'), COALESCE(token_version, 0), COALESCE(must_change_password, 0), created_at
		FROM users WHERE username = ?
	`, targetUsername).Scan(&u.ID, &u.Username, &email, &u.Role, &u.AvatarAsset, &f, &u.DisplayName, &u.Status, &ns, &u.TokenVersion, &mustChange, &u.CreatedAt)
	if err != nil {
		return nil, err
	}
	u.Email = email.String
	u.Frame = f.String
	u.NameStyle = ns.String
	u.MustChangePassword = mustChange == 1
	return &u, nil
}

func ChangePassword(username, oldPassword, newPassword string) error {
	if err := ValidatePassword(newPassword, username); err != nil {
		return fmt.Errorf("%w: %s", os.ErrInvalid, err.Error())
	}

	dbLock.Lock()
	defer dbLock.Unlock()

	var hash string
	if err := db.QueryRow(`SELECT password_hash FROM users WHERE username = ?`, username).Scan(&hash); err != nil {
		return os.ErrNotExist
	}

	if err := bcrypt.CompareHashAndPassword([]byte(hash), []byte(oldPassword)); err != nil {
		return os.ErrPermission
	}

	newHash, err := HashPassword(newPassword)
	if err != nil {
		return err
	}

	_, err = db.Exec(`
		UPDATE users
		SET password_hash = ?, must_change_password = 0, token_version = COALESCE(token_version, 0) + 1
		WHERE username = ?
	`, newHash, username)
	if err != nil {
		return err
	}
	_, _ = db.Exec(`DELETE FROM refresh_tokens WHERE username = ?`, username)
	return nil
}

func DeleteUser(username string) error {
	dbLock.Lock()
	defer dbLock.Unlock()

	if username == "panospds" {
		return fmt.Errorf("cannot delete root administrator")
	}

	res, err := db.Exec("DELETE FROM users WHERE username = ?", username)
	if err != nil {
		return err
	}
	rows, err := res.RowsAffected()
	if err != nil || rows == 0 {
		return os.ErrNotExist
	}
	_, _ = db.Exec("DELETE FROM refresh_tokens WHERE username = ?", username)
	return nil
}

func UpdateUser(username, role, displayName, email, status, password string) (*User, error) {
	if password != "" {
		if err := ValidatePassword(password, username); err != nil {
			return nil, fmt.Errorf("%w: %s", os.ErrInvalid, err.Error())
		}
	}

	dbLock.Lock()
	defer dbLock.Unlock()

	var oldRole string
	if err := db.QueryRow("SELECT role FROM users WHERE username = ?", username).Scan(&oldRole); err != nil {
		return nil, os.ErrNotExist
	}

	var passwordHash string
	if password != "" {
		hash, err := HashPassword(password)
		if err != nil {
			return nil, err
		}
		passwordHash = hash
	}

	roleChanged := role != "" && role != oldRole
	revokeSessions := passwordHash != "" || roleChanged

	if revokeSessions {
		_, err := db.Exec(`
			UPDATE users
			SET role = COALESCE(NULLIF(?, ''), role),
			    display_name = COALESCE(NULLIF(?, ''), display_name),
			    email = COALESCE(NULLIF(?, ''), email),
			    status = COALESCE(NULLIF(?, ''), status),
			    password_hash = COALESCE(NULLIF(?, ''), password_hash),
			    must_change_password = CASE WHEN ? != '' THEN 0 ELSE must_change_password END,
			    token_version = COALESCE(token_version, 0) + 1
			WHERE username = ?
		`, role, displayName, email, status, passwordHash, passwordHash, username)
		if err != nil {
			return nil, err
		}
		_, _ = db.Exec("DELETE FROM refresh_tokens WHERE username = ?", username)
	} else {
		_, err := db.Exec(`
			UPDATE users
			SET role = COALESCE(NULLIF(?, ''), role),
			    display_name = COALESCE(NULLIF(?, ''), display_name),
			    email = COALESCE(NULLIF(?, ''), email),
			    status = COALESCE(NULLIF(?, ''), status)
			WHERE username = ?
		`, role, displayName, email, status, username)
		if err != nil {
			return nil, err
		}
	}

	var u User
	var exEmail sql.NullString
	var frame sql.NullString
	var nameStyle sql.NullString
	var mustChange int
	err := db.QueryRow(`
		SELECT id, username, COALESCE(email, ''), role, avatar_asset, COALESCE(frame, 'none'), display_name, status, COALESCE(name_style, 'default'), COALESCE(token_version, 0), COALESCE(must_change_password, 0), created_at
		FROM users WHERE username = ?
	`, username).Scan(&u.ID, &u.Username, &exEmail, &u.Role, &u.AvatarAsset, &frame, &u.DisplayName, &u.Status, &nameStyle, &u.TokenVersion, &mustChange, &u.CreatedAt)
	if err != nil {
		return nil, err
	}
	u.Email = exEmail.String
	u.Frame = frame.String
	u.NameStyle = nameStyle.String
	u.MustChangePassword = mustChange == 1
	return &u, nil
}

// BumpTokenVersion invalidates all existing access tokens for a user.
func BumpTokenVersion(username string) error {
	dbLock.Lock()
	defer dbLock.Unlock()
	_, err := db.Exec(`UPDATE users SET token_version = COALESCE(token_version, 0) + 1 WHERE username = ?`, username)
	_, _ = db.Exec(`DELETE FROM refresh_tokens WHERE username = ?`, username)
	return err
}

func hashToken(raw string) string {
	sum := sha256.Sum256([]byte(raw))
	return hex.EncodeToString(sum[:])
}

// IssueRefreshToken creates a 30-day rotating refresh token stored hashed in SQLite.
func IssueRefreshToken(username string) (string, time.Time, error) {
	rawBytes := make([]byte, 32)
	if _, err := rand.Read(rawBytes); err != nil {
		return "", time.Time{}, err
	}
	raw := hex.EncodeToString(rawBytes)
	exp := time.Now().Add(30 * 24 * time.Hour)

	dbLock.Lock()
	defer dbLock.Unlock()
	_, _ = db.Exec(`DELETE FROM refresh_tokens WHERE expires_at < ?`, time.Now().Unix())
	_, err := db.Exec(`INSERT INTO refresh_tokens (token_hash, username, expires_at, created_at) VALUES (?, ?, ?, ?)`,
		hashToken(raw), username, exp.Unix(), time.Now().Unix())
	if err != nil {
		return "", time.Time{}, err
	}
	return raw, exp, nil
}

// RotateRefreshToken validates and consumes an existing refresh token and issues a replacement.
func RotateRefreshToken(raw string) (*User, string, time.Time, error) {
	if raw == "" {
		return nil, "", time.Time{}, os.ErrInvalid
	}
	h := hashToken(raw)

	dbLock.Lock()
	defer dbLock.Unlock()

	var username string
	var exp int64
	err := db.QueryRow(`SELECT username, expires_at FROM refresh_tokens WHERE token_hash = ?`, h).Scan(&username, &exp)
	if err != nil {
		return nil, "", time.Time{}, os.ErrNotExist
	}
	_, _ = db.Exec(`DELETE FROM refresh_tokens WHERE token_hash = ?`, h)
	if time.Now().Unix() > exp {
		return nil, "", time.Time{}, os.ErrDeadlineExceeded
	}

	var u User
	var email, frame, nameStyle sql.NullString
	var mustChange int
	err = db.QueryRow(`
		SELECT id, username, COALESCE(email, ''), role, avatar_asset, COALESCE(frame, 'none'), display_name, status, COALESCE(name_style, 'default'), COALESCE(token_version, 0), COALESCE(must_change_password, 0), created_at
		FROM users WHERE username = ?
	`, username).Scan(&u.ID, &u.Username, &email, &u.Role, &u.AvatarAsset, &frame, &u.DisplayName, &u.Status, &nameStyle, &u.TokenVersion, &mustChange, &u.CreatedAt)
	if err != nil {
		return nil, "", time.Time{}, os.ErrNotExist
	}
	u.Email = email.String
	u.Frame = frame.String
	u.NameStyle = nameStyle.String
	u.MustChangePassword = mustChange == 1

	rawBytes := make([]byte, 32)
	if _, err := rand.Read(rawBytes); err != nil {
		return nil, "", time.Time{}, err
	}
	newRaw := hex.EncodeToString(rawBytes)
	newExp := time.Now().Add(30 * 24 * time.Hour)
	if _, err := db.Exec(`INSERT INTO refresh_tokens (token_hash, username, expires_at, created_at) VALUES (?, ?, ?, ?)`,
		hashToken(newRaw), u.Username, newExp.Unix(), time.Now().Unix()); err != nil {
		return nil, "", time.Time{}, err
	}
	return &u, newRaw, newExp, nil
}

func RevokeRefreshToken(raw string) {
	if raw == "" {
		return
	}
	dbLock.Lock()
	defer dbLock.Unlock()
	_, _ = db.Exec(`DELETE FROM refresh_tokens WHERE token_hash = ?`, hashToken(raw))
}

func RecordLoginAudit(username, ip string, success bool, reason string) {
	dbLock.Lock()
	defer dbLock.Unlock()
	succ := 0
	if success {
		succ = 1
	}
	_, _ = db.Exec(`INSERT INTO login_audit (username, ip, success, reason, created_at) VALUES (?, ?, ?, ?, ?)`,
		username, ip, succ, reason, time.Now().Unix())
	// Keep audit table bounded
	_, _ = db.Exec(`DELETE FROM login_audit WHERE id NOT IN (SELECT id FROM login_audit ORDER BY id DESC LIMIT 1000)`)
}

func GetRecentLoginAudit(limit int) []map[string]any {
	if limit <= 0 || limit > 200 {
		limit = 50
	}
	dbLock.RLock()
	defer dbLock.RUnlock()
	rows, err := db.Query(`SELECT id, username, ip, success, reason, created_at FROM login_audit ORDER BY id DESC LIMIT ?`, limit)
	if err != nil {
		return []map[string]any{}
	}
	defer rows.Close()
	out := []map[string]any{}
	for rows.Next() {
		var id, succ, created int64
		var username, ip, reason string
		if err := rows.Scan(&id, &username, &ip, &succ, &reason, &created); err == nil {
			out = append(out, map[string]any{
				"id":         id,
				"username":   username,
				"ip":         ip,
				"success":    succ == 1,
				"reason":     reason,
				"created_at": created,
			})
		}
	}
	return out
}
