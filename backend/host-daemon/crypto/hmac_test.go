package crypto

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"testing"
)

func TestHMACSignAndVerifyNoDefaultSecret(t *testing.T) {
	sig := SignHMAC("hello-lifeos")
	if sig == "" {
		t.Fatal("expected non-empty signature")
	}
	if !VerifyHMAC("hello-lifeos", sig) {
		t.Fatal("expected valid signature to verify")
	}
	if VerifyHMAC("tampered", sig) {
		t.Fatal("expected tampered payload to fail verification")
	}

	// Ensure signature does NOT match the old hardcoded default secret
	mac := hmac.New(sha256.New, []byte("default_hmac_secret_change_me"))
	mac.Write([]byte("hello-lifeos"))
	forged := hex.EncodeToString(mac.Sum(nil))
	if VerifyHMAC("hello-lifeos", forged) {
		t.Fatal("signature made with old hardcoded default secret must not verify")
	}
}
