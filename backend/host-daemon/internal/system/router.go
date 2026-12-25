package system

import (
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strings"

	"lifeos/host-daemon/internal/auth/middleware"
	"lifeos/host-daemon/internal/version"
)

func RegisterRoutes(mux *http.ServeMux) {
	mux.HandleFunc("/api/v1/system/settings", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			settings, err := loadSettings()
			if err != nil {
				http.Error(w, err.Error(), http.StatusInternalServerError)
				return
			}
			w.Header().Set("Content-Type", "application/json")
			json.NewEncoder(w).Encode(settings)
			return
		}

		if r.Method == http.MethodPost {
			settings, err := loadSettings()
			if err != nil {
				http.Error(w, err.Error(), http.StatusInternalServerError)
				return
			}

			childLockEnabled := false
			for _, s := range settings {
				if s.Key == "child_lock_enabled" && s.Value == "true" {
					childLockEnabled = true
					break
				}
			}

			// Real Child Lock Interceptor: role comes from the verified JWT,
			// never from a client-settable header.
			userRole, _ := r.Context().Value(middleware.RoleContextKey).(string)
			if childLockEnabled && userRole == "CHILD" {
				http.Error(w, "Unauthorized: System is locked via Child Lock", http.StatusForbidden)
				return
			}

			var newSetting Setting
			if err := json.NewDecoder(r.Body).Decode(&newSetting); err != nil {
				http.Error(w, "Bad Request", http.StatusBadRequest)
				return
			}
			settings, err = loadSettings()
			if err != nil {
				http.Error(w, err.Error(), http.StatusInternalServerError)
				return
			}

			found := false
			for i, s := range settings {
				if s.Key == newSetting.Key {
					settings[i].Value = newSetting.Value
					settings[i].UpdatedAt = newSetting.UpdatedAt
					found = true
					break
				}
			}
			if !found {
				settings = append(settings, newSetting)
			}

			if err := saveSettings(settings); err != nil {
				http.Error(w, err.Error(), http.StatusInternalServerError)
				return
			}

			w.Header().Set("Content-Type", "application/json")
			json.NewEncoder(w).Encode(map[string]string{"status": "success"})
			return
		}

		http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
	})


	mux.HandleFunc("/api/v1/system/apps/categorize", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
			return
		}

		var req CategorizeRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, "Bad Request", http.StatusBadRequest)
			return
		}

		categories := make(map[string]string)
		geminiKey := os.Getenv("GEMINI_API_KEY")

		if geminiKey != "" && len(req.Apps) > 0 {
			classified, err := classifyAppsWithGemini(geminiKey, req.Apps)
			if err == nil {
				categories = classified
			} else {
				log.Printf("Gemini classification failed: %v. Falling back to heuristics.", err)
				for _, app := range req.Apps {
					categories[app.PackageName] = classifyAppHeuristically(app.PackageName, app.Name)
				}
			}
		} else {
			for _, app := range req.Apps {
				categories[app.PackageName] = classifyAppHeuristically(app.PackageName, app.Name)
			}
		}

		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]interface{}{
			"categories": categories,
		})
	})

	mux.HandleFunc("/api/v1/system/presets", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")

		if r.Method == http.MethodGet {
			presets, err := GetAllPresets()
			if err != nil {
				http.Error(w, err.Error(), http.StatusInternalServerError)
				return
			}
			json.NewEncoder(w).Encode(map[string]interface{}{
				"presets": presets,
			})
			return
		}

		if r.Method == http.MethodPost {
			var payload struct {
				Name    string                 `json:"name"`
				Data    map[string]interface{} `json:"data"`
				Presets map[string]interface{} `json:"presets"`
			}

			if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
				http.Error(w, "Invalid JSON payload", http.StatusBadRequest)
				return
			}

			// Batch presets backup
			if len(payload.Presets) > 0 {
				for name, pData := range payload.Presets {
					if mapData, ok := pData.(map[string]interface{}); ok {
						_ = SavePreset(name, mapData)
					}
				}
				json.NewEncoder(w).Encode(map[string]string{"status": "success", "message": "Presets synced to cloud"})
				return
			}

			// Single preset save
			if payload.Name == "" || payload.Data == nil {
				http.Error(w, "Missing name or data", http.StatusBadRequest)
				return
			}

			if err := SavePreset(payload.Name, payload.Data); err != nil {
				http.Error(w, err.Error(), http.StatusInternalServerError)
				return
			}

			json.NewEncoder(w).Encode(map[string]string{"status": "success", "message": "Preset saved"})
			return
		}

		if r.Method == http.MethodDelete {
			name := r.URL.Query().Get("name")
			if name == "" {
				http.Error(w, "Missing name query parameter", http.StatusBadRequest)
				return
			}

			if err := DeletePreset(name); err != nil {
				http.Error(w, err.Error(), http.StatusInternalServerError)
				return
			}

			json.NewEncoder(w).Encode(map[string]string{"status": "success", "message": "Preset deleted"})
			return
		}

		http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
	})

	mux.HandleFunc("/api/v1/system/version", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		sm := version.NewSnapshotManager("./data")
		json.NewEncoder(w).Encode(map[string]interface{}{
			"manifest": version.Current(),
			"state":    sm.LoadState(),
		})
	})

	mux.HandleFunc("/api/v1/system/updates/latest", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")

		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusOK)
			return
		}

		if r.Method != http.MethodGet {
			http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
			return
		}

		force := r.URL.Query().Get("refresh") == "true"
		rel, err := GetLatestRelease(force)
		if err != nil {
			http.Error(w, fmt.Sprintf("Failed to fetch release: %v", err), http.StatusInternalServerError)
			return
		}

		json.NewEncoder(w).Encode(rel)
	})

	mux.HandleFunc("/api/v1/system/updates/releases", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		releases, err := ListReleases()
		if err != nil {
			http.Error(w, fmt.Sprintf("Failed to list releases: %v", err), http.StatusInternalServerError)
			return
		}
		sm := version.NewSnapshotManager("./data")
		state := sm.LoadState()
		latestTag := ""
		if len(releases) > 0 {
			latestTag = releases[0].TagName
		}
		json.NewEncoder(w).Encode(map[string]interface{}{
			"installed_version": state.InstalledVersion,
			"installed_build":   state.InstalledBuild,
			"previous_version":  state.PreviousVersion,
			"rollback_snapshot": state.RollbackSnapshot,
			"latest_tag":        latestTag,
			"releases":          releases,
		})
	})

	mux.HandleFunc("/api/v1/system/updates/compatibility", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
			return
		}
		targetParam := strings.TrimSpace(r.URL.Query().Get("target"))
		if targetParam == "" {
			http.Error(w, "Missing target query parameter", http.StatusBadRequest)
			return
		}
		cur := version.Current()
		currentParam := strings.TrimSpace(r.URL.Query().Get("current"))
		if currentParam == "" {
			currentParam = cur.Version
		}
		platform := strings.TrimSpace(r.URL.Query().Get("platform"))
		confirmBackup := r.URL.Query().Get("confirm_backup") == "true"

		req := version.TransitionRequest{
			CurrentVersion:        currentParam,
			TargetVersion:         targetParam,
			Platform:              platform,
			CurrentDriftSchema:    cur.Components.ClientDriftSchema,
			TargetDriftSchema:     cur.Components.ClientDriftSchema,
			CurrentAuthSchema:     cur.Components.BackendAuthSchema,
			TargetAuthSchema:      cur.Components.BackendAuthSchema,
			CurrentAPIVersion:     cur.APIVersion,
			TargetAPIVersion:      cur.APIVersion,
			TargetAvailable:       false,
			ExplicitConfirmBackup: confirmBackup,
		}

		if ledger, err := version.LoadDefaultLedger(); err == nil {
			if rec, ok := ledger.Find(targetParam); ok {
				req.TargetAvailable = true
				req.TargetDriftSchema = rec.ClientDriftSchema
				req.TargetAuthSchema = rec.BackendAuthSchema
				req.TargetAPIVersion = rec.APIVersion
				req.TargetBreaking = rec.Breaking
				req.TargetMinCompatFrom = rec.MinCompatibleFrom
				req.ReversibleMigrations = rec.ReversibleMigrations
				if _, ok := rec.Artifacts["apk"]; ok {
					req.TargetHasChecksum = true
				}
				if _, ok := rec.Artifacts["zip"]; ok {
					req.TargetHasChecksum = true
				}
			}
		}
		if !req.TargetAvailable {
			if rel, err := GetReleaseByTag(targetParam); err == nil {
				req.TargetAvailable = rel.ApkURL != "" || rel.ZipURL != ""
				req.TargetHasChecksum = rel.SHA256Apk != "" || rel.SHA256Zip != ""
				if rel.APIVersion > 0 {
					req.TargetAPIVersion = rel.APIVersion
				}
				if rel.ClientDriftSchema > 0 {
					req.TargetDriftSchema = rel.ClientDriftSchema
				}
				if rel.BackendAuthSchema > 0 {
					req.TargetAuthSchema = rel.BackendAuthSchema
				}
				req.TargetBreaking = rel.Breaking
				req.TargetMinCompatFrom = rel.MinCompatibleFrom
				req.ReversibleMigrations = rel.ReversibleMigrations
			}
		}

		report, err := version.EvaluateTransition(req)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(report)
	})

	mux.HandleFunc("/api/v1/system/updates/download", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusOK)
			return
		}

		if r.Method != http.MethodGet {
			http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
			return
		}

		assetType := strings.ToLower(strings.TrimSpace(r.URL.Query().Get("asset")))
		if assetType == "" {
			assetType = "apk"
		}
		requestedVersion := strings.TrimSpace(r.URL.Query().Get("version"))
		requestedABI := strings.TrimSpace(r.URL.Query().Get("abi"))
		requestedFile := strings.TrimSpace(r.URL.Query().Get("file"))

		var rel *ReleaseInfo
		var err error
		if requestedVersion != "" {
			rel, err = GetReleaseByTag(requestedVersion)
		} else {
			rel, err = GetLatestRelease(false)
		}
		if err != nil {
			http.Error(w, fmt.Sprintf("Failed to get release info: %v", err), http.StatusNotFound)
			return
		}

		var cachedPath string
		switch assetType {
		case "delta":
			cachedPath, err = DownloadAndCacheDeltaFile(rel, requestedFile)
		case "delta-manifest":
			cachedPath, err = DownloadAndCacheDeltaManifest(rel)
		case "apk":
			if requestedABI != "" {
				cachedPath, err = DownloadAndCacheAbiApk(rel, requestedABI)
			} else {
				cachedPath, err = DownloadAndCacheAsset(rel, assetType)
			}
		default:
			cachedPath, err = DownloadAndCacheAsset(rel, assetType)
		}
		if err != nil {
			status := http.StatusInternalServerError
			if strings.Contains(err.Error(), "invalid") || strings.Contains(err.Error(), "not found") {
				status = http.StatusBadRequest
			}
			http.Error(w, fmt.Sprintf("Failed to download asset: %v", err), status)
			return
		}

		filename := filepath.Base(cachedPath)
		w.Header().Set("Content-Disposition", fmt.Sprintf("attachment; filename=\"%s\"", filename))
		switch {
		case strings.HasSuffix(filename, ".apk"):
			w.Header().Set("Content-Type", "application/vnd.android.package-archive")
		case strings.HasSuffix(filename, ".json"):
			w.Header().Set("Content-Type", "application/json")
		case strings.HasSuffix(filename, ".ldp"):
			w.Header().Set("Content-Type", "application/octet-stream")
		default:
			w.Header().Set("Content-Type", "application/zip")
		}

		http.ServeFile(w, r, cachedPath)
	})

	// Admin-only snapshot & rollback endpoints (protected by JWT middleware in main.go).
	mux.HandleFunc("/api/v1/system/updates/snapshots", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
			return
		}
		role, _ := r.Context().Value(middleware.RoleContextKey).(string)
		if role != "ADMIN" {
			http.Error(w, "Forbidden: ADMIN role required", http.StatusForbidden)
			return
		}
		sm := version.NewSnapshotManager("./data")
		list, err := sm.ListSnapshots()
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]interface{}{"snapshots": list})
	})

	mux.HandleFunc("/api/v1/system/updates/snapshot", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
			return
		}
		role, _ := r.Context().Value(middleware.RoleContextKey).(string)
		if role != "ADMIN" {
			http.Error(w, "Forbidden: ADMIN role required", http.StatusForbidden)
			return
		}
		var req struct {
			Reason string `json:"reason"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		if strings.TrimSpace(req.Reason) == "" {
			req.Reason = "manual-admin-snapshot"
		}
		sm := version.NewSnapshotManager("./data")
		snap, err := sm.CreateSnapshot(req.Reason)
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(snap)
	})

	mux.HandleFunc("/api/v1/system/updates/rollback", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "Method Not Allowed", http.StatusMethodNotAllowed)
			return
		}
		role, _ := r.Context().Value(middleware.RoleContextKey).(string)
		if role != "ADMIN" {
			http.Error(w, "Forbidden: ADMIN role required", http.StatusForbidden)
			return
		}
		var req struct {
			SnapshotID string `json:"snapshot_id"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || strings.TrimSpace(req.SnapshotID) == "" {
			http.Error(w, "Missing snapshot_id", http.StatusBadRequest)
			return
		}
		sm := version.NewSnapshotManager("./data")
		restored, safetyID, err := sm.RollbackToSnapshot(req.SnapshotID)
		if err != nil {
			http.Error(w, err.Error(), http.StatusConflict)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]interface{}{
			"status":             "rolled_back",
			"restored_snapshot":  restored,
			"safety_snapshot_id": safetyID,
			"note":               "Restart lifeos-host-daemon to reload database connections against the restored files.",
		})
	})
}

