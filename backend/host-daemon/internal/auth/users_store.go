package auth

import (
	"crypto/rand"
	"database/sql"
	"encoding/base64"
	"log"
	"os"
	"path/filepath"
	"sync"
	"time"

	"lifeos/host-daemon/internal/auth/middleware"
	_ "modernc.org/sqlite"
)

var (
	dbLock sync.RWMutex
	db     *sql.DB
)

func init() {
	if err := os.MkdirAll("./data", 0700); err != nil {
		log.Printf("Error creating data directory: %v", err)
	}

	var err error
	db, err = sql.Open("sqlite", "./data/lifeos.db")
	if err != nil {
		log.Fatalf("Error opening SQLite database: %v", err)
	}
	_, _ = db.Exec("PRAGMA busy_timeout = 5000;")

	initTables()
	seedAdminIfNeeded()

	// Wire live DB user lookup into JWT middleware so role, existence,
	// token_version, and must_change_password are verified on every request.
	middleware.UserLookup = GetUserAuthState
}

func initTables() {
	query := `
	CREATE TABLE IF NOT EXISTS users (
		id TEXT PRIMARY KEY,
		username TEXT UNIQUE,
		email TEXT,
		password_hash TEXT,
		role TEXT,
		avatar_asset TEXT,
		display_name TEXT,
		status TEXT,
		token_version INTEGER NOT NULL DEFAULT 0,
		must_change_password INTEGER NOT NULL DEFAULT 0,
		created_at INTEGER
	);
	CREATE TABLE IF NOT EXISTS refresh_tokens (
		token_hash TEXT PRIMARY KEY,
		username TEXT NOT NULL,
		expires_at INTEGER NOT NULL,
		created_at INTEGER NOT NULL
	);
	CREATE TABLE IF NOT EXISTS login_audit (
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		username TEXT NOT NULL,
		ip TEXT NOT NULL,
		success INTEGER NOT NULL,
		reason TEXT NOT NULL DEFAULT '',
		created_at INTEGER NOT NULL
	);
	CREATE TABLE IF NOT EXISTS login_throttle (
		key TEXT PRIMARY KEY,
		fail_count INTEGER NOT NULL DEFAULT 0,
		last_fail INTEGER NOT NULL DEFAULT 0,
		locked_until INTEGER NOT NULL DEFAULT 0
	);`
	_, err := db.Exec(query)
	if err != nil {
		log.Fatalf("Error creating auth tables in SQLite: %v", err)
	}

	// Safe migrations for existing databases
	_, _ = db.Exec("ALTER TABLE users ADD COLUMN email TEXT;")
	_, _ = db.Exec("ALTER TABLE users ADD COLUMN frame TEXT DEFAULT 'none';")
	_, _ = db.Exec("ALTER TABLE users ADD COLUMN name_style TEXT DEFAULT 'default';")
	_, _ = db.Exec("ALTER TABLE users ADD COLUMN token_version INTEGER NOT NULL DEFAULT 0;")
	_, _ = db.Exec("ALTER TABLE users ADD COLUMN must_change_password INTEGER NOT NULL DEFAULT 0;")
}

func generateRandomPassword() (string, error) {
	b := make([]byte, 18)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(b), nil
}

// seedAdminIfNeeded creates an initial admin ONLY when the users table is completely empty.
// It NEVER overwrites existing passwords on restart and NEVER embeds hardcoded passwords.
func seedAdminIfNeeded() {
	dbLock.Lock()
	defer dbLock.Unlock()

	var totalUsers int
	if err := db.QueryRow("SELECT COUNT(*) FROM users").Scan(&totalUsers); err != nil {
		log.Printf("auth: failed to count users: %v", err)
		return
	}
	if totalUsers > 0 {
		return
	}

	initialPW := os.Getenv("LIFEOS_ADMIN_INITIAL_PASSWORD")
	generated := false
	if initialPW == "" {
		var err error
		initialPW, err = generateRandomPassword()
		if err != nil {
			log.Fatalf("auth: failed to generate initial admin password: %v", err)
		}
		generated = true
	}

	hash, err := HashPassword(initialPW)
	if err != nil {
		log.Fatalf("auth: failed to hash initial admin password: %v", err)
	}

	_, err = db.Exec(`
		INSERT INTO users (id, username, email, password_hash, role, avatar_asset, frame, display_name, status, name_style, token_version, must_change_password, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	`, "u-admin-1", "panospds", "", hash, "ADMIN", "", "none", "Panos PDS", "System Administrator", "default", 0, 1, time.Now().Unix())
	if err != nil {
		log.Printf("auth: failed to seed initial admin: %v", err)
		return
	}

	if generated {
		pwFile := filepath.Join(".", "data", "initial_admin_password")
		if err := os.WriteFile(pwFile, []byte(initialPW+"\n"), 0600); err != nil {
			log.Printf("auth: initial admin account 'panospds' created; failed to write %s: %v", pwFile, err)
		} else {
			log.Printf("auth: fresh install — initial admin account 'panospds' created. One-time password saved to %s (mode 0600). Change it on first login.", pwFile)
		}
	} else {
		log.Printf("auth: fresh install — initial admin account 'panospds' created from LIFEOS_ADMIN_INITIAL_PASSWORD. Change it on first login.")
	}
}
