package crypto

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"log"
	"os"
	"path/filepath"
	"sync"
)

var (
	hmacSecretOnce sync.Once
	hmacSecret     []byte
)

// getHmacSecret loads HMAC_SECRET from env, or persists a cryptographically random
// 32-byte key in data/hmac_secret (mode 0600). Never falls back to a hardcoded secret.
func getHmacSecret() []byte {
	hmacSecretOnce.Do(func() {
		if secret := os.Getenv("HMAC_SECRET"); secret != "" {
			hmacSecret = []byte(secret)
			return
		}

		path := filepath.Join(".", "data", "hmac_secret")
		if data, err := os.ReadFile(path); err == nil && len(data) >= 32 {
			hmacSecret = data
			return
		}

		raw := make([]byte, 32)
		if _, err := rand.Read(raw); err != nil {
			log.Fatalf("crypto: failed to generate random HMAC secret: %v", err)
		}
		secret := []byte(hex.EncodeToString(raw))
		if err := os.MkdirAll(filepath.Dir(path), 0700); err == nil {
			if err := os.WriteFile(path, secret, 0600); err != nil {
				log.Printf("crypto: warning: could not persist HMAC secret to %s: %v", path, err)
			}
		} else {
			log.Printf("crypto: warning: could not create %s: %v", filepath.Dir(path), err)
		}
		hmacSecret = secret
	})
	return hmacSecret
}

// SignHMAC returns the hex-encoded HMAC-SHA256 signature for message.
func SignHMAC(message string) string {
	mac := hmac.New(sha256.New, getHmacSecret())
	mac.Write([]byte(message))
	return hex.EncodeToString(mac.Sum(nil))
}

func VerifyHMAC(message, providedSignature string) bool {
	expectedSignature := SignHMAC(message)
	return hmac.Equal([]byte(expectedSignature), []byte(providedSignature))
}
