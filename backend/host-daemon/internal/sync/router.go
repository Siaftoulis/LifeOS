package sync

import (
	"net/http"
)

// RegisterRoutes wires the vault side of the daemon. Client-side sync is a
// single engine: the outbox queue in client/lib/api_client.dart, which posts
// to /api/v1/<domain>. The old gzip "/api/sync/push" handler decoded the body
// and threw it away, so it was removed.
func RegisterRoutes(mux *http.ServeMux) {
	mux.HandleFunc("/api/update/download", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/vnd.android.package-archive")
		http.ServeFile(w, r, "../../client/build/app/outputs/flutter-apk/app-profile.apk")
	})

	mux.HandleFunc("/api/sync/vault/stream", HandleVaultSyncStream)

	// Vault Watcher setup
	go InitVaultWatcher("../../vault")
}
