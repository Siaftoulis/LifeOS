package auth

import (
	"errors"
	"strings"
	"unicode/utf8"

	"golang.org/x/crypto/bcrypt"
)

const (
	MinPasswordLength = 12
	MaxPasswordBytes  = 72
	BcryptCost        = 12
)

var commonPasswords = map[string]bool{
	"password":     true,
	"password1234": true,
	"123456789012": true,
	"1234567890":   true,
	"qwerty123456": true,
	"letmein12345": true,
	"admin1234567": true,
	"welcome12345": true,
	"lifeos123456": true,
	"panospds1234": true,
	"000000000000": true,
	"111111111111": true,
}

// ValidatePassword enforces the shared password policy across user creation,
// self-registration, password change, and admin password resets.
func ValidatePassword(password, username string) error {
	if strings.TrimSpace(password) == "" {
		return errors.New("password cannot be empty or whitespace-only")
	}
	if len(password) > MaxPasswordBytes {
		return errors.New("password exceeds maximum length of 72 bytes")
	}
	if utf8.RuneCountInString(password) < MinPasswordLength {
		return errors.New("password must be at least 12 characters long")
	}
	lower := strings.ToLower(strings.TrimSpace(password))
	if commonPasswords[lower] {
		return errors.New("password is too common; choose a stronger password")
	}
	if u := strings.ToLower(strings.TrimSpace(username)); len(u) >= 3 && strings.Contains(lower, u) {
		return errors.New("password must not contain your username")
	}
	return nil
}

// HashPassword hashes a plaintext password with bcrypt at BcryptCost (12).
func HashPassword(password string) (string, error) {
	hash, err := bcrypt.GenerateFromPassword([]byte(password), BcryptCost)
	if err != nil {
		return "", err
	}
	return string(hash), nil
}
