package main

import (
	"crypto/tls"
	"encoding/json"
	"lifeos/host-daemon/internal/accounting"
	"lifeos/host-daemon/internal/auth"
	"lifeos/host-daemon/internal/auth/middleware"
	"lifeos/host-daemon/internal/automations"
	"lifeos/host-daemon/internal/backup"
	"lifeos/host-daemon/internal/banking"
	"lifeos/host-daemon/internal/books"
	"lifeos/host-daemon/internal/calendar"
	"lifeos/host-daemon/internal/chat"
	"lifeos/host-daemon/internal/chtm"
	"lifeos/host-daemon/internal/cloud"
	"lifeos/host-daemon/internal/darkweb"
	"lifeos/host-daemon/internal/devsim"
	"lifeos/host-daemon/internal/engine"
	"lifeos/host-daemon/internal/events"
	"lifeos/host-daemon/internal/flashcards"
	"lifeos/host-daemon/internal/gallery"
	"lifeos/host-daemon/internal/home"
	"lifeos/host-daemon/internal/illness"
	"lifeos/host-daemon/internal/infinity"
	"lifeos/host-daemon/internal/kb"
	"lifeos/host-daemon/internal/knowledge"
	"lifeos/host-daemon/internal/location"
	"lifeos/host-daemon/internal/markdown"
	"lifeos/host-daemon/internal/media"
	"lifeos/host-daemon/internal/movies"
	"lifeos/host-daemon/internal/music"
	"lifeos/host-daemon/internal/notes"
	"lifeos/host-daemon/internal/oauth"
	"lifeos/host-daemon/internal/player"
	"lifeos/host-daemon/internal/points"
	"lifeos/host-daemon/internal/prayers"
	"lifeos/host-daemon/internal/sandbox"
	"lifeos/host-daemon/internal/sync"
	"lifeos/host-daemon/internal/system"
	"lifeos/host-daemon/internal/telemetry"
	"lifeos/host-daemon/internal/version"
	"lifeos/host-daemon/internal/vm"
	"lifeos/host-daemon/internal/voice"
	"lifeos/host-daemon/internal/youtube"
	"lifeos/host-daemon/internal/zen"
	"log"
	"net/http"
	"net/url"
	"os"
	"strings"
)

func main() {
	mux := http.NewServeMux()
	mux.HandleFunc("/api/v1/action", handleAction)

	if err := gallery.InitDB("./data"); err != nil {
		log.Printf("Gallery DB init error: %v", err)
	}

	if err := movies.InitDB("./data"); err != nil {
		log.Printf("Movies DB init error: %v", err)
	}

	if err := books.InitDB("./data"); err != nil {
		log.Printf("Books DB init error: %v", err)
	}

	if err := banking.InitDB("./data"); err != nil {
		log.Printf("Banking DB init error: %v", err)
	}

	if err := player.InitDB("./data"); err != nil {
		log.Printf("Player DB init error: %v", err)
	}

	if err := knowledge.InitDB("./data"); err != nil {
		log.Printf("Knowledge DB init error: %v", err)
	}

	if err := flashcards.InitDB("./data"); err != nil {
		log.Printf("Flashcards DB init error: %v", err)
	}

	if err := music.InitDB("./data"); err != nil {
		log.Printf("Music DB init error: %v", err)
	}

	if err := home.InitDB("./data"); err != nil {
		log.Printf("Home DB init error: %v", err)
	}

	if err := infinity.InitDB("./data"); err != nil {
		log.Printf("Infinity DB init error: %v", err)
	}

	if err := backup.InitDB("./data"); err != nil {
		log.Printf("Backup DB init error: %v", err)
	}

	if err := darkweb.InitDB("./data"); err != nil {
		log.Printf("Darkweb DB init error: %v", err)
	}

	if err := vm.InitDB("./data"); err != nil {
		log.Printf("VM DB init error: %v", err)
	}

	if err := voice.InitDB("./data"); err != nil {
		log.Printf("Voice DB init error: %v", err)
	}

	if err := youtube.InitDB("./data"); err != nil {
		log.Printf("YouTube DB init error: %v", err)
	}

	if err := system.InitDB("./data"); err != nil {
		log.Printf("System DB init error: %v", err)
	}

	if err := sync.InitDB("./data"); err != nil {
		log.Printf("Sync DB init error: %v", err)
	}

	if err := engine.InitDB("./data"); err != nil {
		log.Printf("Engine DB init error: %v", err)
	}

	if err := sandbox.InitDB("./data"); err != nil {
		log.Printf("Sandbox DB init error: %v", err)
	}

	if err := devsim.InitDB("./data"); err != nil {
		log.Printf("DevSim DB init error: %v", err)
	}

	if err := zen.InitDB("./data"); err != nil {
		log.Printf("Zen DB init error: %v", err)
	}

	if err := prayers.InitDB("./data"); err != nil {
		log.Printf("Prayers DB init error: %v", err)
	}

	if err := chat.InitDB("./data"); err != nil {
		log.Printf("Chat DB init error: %v", err)
	}

	sync.RegisterRoutes(mux)
	chat.RegisterRoutes(mux)
	markdown.RegisterRoutes(mux, "./data/markdown")
	notes.RegisterRoutes(mux, "./vault")
	media.RegisterRoutes(mux, "./data/media")
	location.RegisterRoutes(mux)
	system.RegisterRoutes(mux)
	accounting.RegisterRoutes(mux, "./data/accounting")
	banking.RegisterRoutes(mux)
	books.RegisterRoutes(mux)
	voice.RegisterRoutes(mux)
	calendar.RegisterRoutes(mux)
	cloud.RegisterRoutes(mux)
	sandbox.RegisterRoutes(mux)
	darkweb.RegisterRoutes(mux)
	flashcards.RegisterRoutes(mux)
	home.RegisterRoutes(mux)
	auth.RegisterRoutes(mux)
	kb.RegisterRoutes(mux)
	movies.RegisterRoutes(mux)
	music.RegisterRoutes(mux)
	gallery.RegisterRoutes(mux)
	backup.RegisterRoutes(mux)
	chtm.RegisterRoutes(mux)
	points.RegisterRoutes(mux)
	infinity.RegisterRoutes(mux)
	vm.RegisterRoutes(mux)
	youtube.RegisterRoutes(mux)
	youtube.SetGoogleAuthProvider(&youtube.GoogleAuthProvider{
		GetSession:  music.GetGoogleAccountSession,
		SignOrigin:  music.BuildSAPISIDHash,
		MarkExpired: music.MarkGoogleAccountExpired,
		SignStream:  music.SignStreamURL,
	})
	devsim.RegisterRoutes(mux)
	illness.RegisterRoutes(mux)
	player.RegisterRoutes(mux)
	knowledge.RegisterRoutes(mux)
	engine.RegisterRoutes(mux)
	zen.RegisterRoutes(mux)
	telemetry.RegisterRoutes(mux)
	prayers.RegisterRoutes(mux)

	// The ecosystem brain: every cross-domain rule lives here. Publishing
	// modules never know their listeners; listeners never know each other.
	automations.Register()

	// Push every bus fact to connected clients (app + web portal).
	events.Start()
	mux.HandleFunc("/api/v1/events", events.HandleEvents)

	// OAuth SSO (GitHub/Google) for family members; 503 if not configured
	mux.HandleFunc("/api/v1/auth/oauth/providers", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(oauth.EnabledProviders())
	})
	for _, p := range []string{"github", "google"} {
		mux.HandleFunc("/api/v1/auth/oauth/"+p+"/start", oauth.HandleStart(p))
		mux.HandleFunc("/api/v1/auth/oauth/"+p+"/callback", oauth.HandleCallback(p))
	}

	mux.HandleFunc("/api/v1/ping", func(w http.ResponseWriter, r *http.Request) {
		cur := version.Current()
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]interface{}{
			"status":       "ok",
			"server":       "lifeos-host-daemon",
			"version":      cur.Version,
			"build_number": cur.BuildNumber,
			"channel":      cur.Channel,
			"api_version":  cur.APIVersion,
			"commit_sha":   cur.CommitSHA,
		})
	})

	// Web portal: family browser access (login + modules) served at / with Gzip & smart caching
	mux.Handle("/", newWebPortalHandler("./web"))

	// Global auth gate: every /api/ route requires a valid session except an explicit
	// minimal public allowlist (read-only media embeds, liturgical texts, OTA updates,
	// login/register/refresh/logout/OAuth, and WS endpoints that verify tokens themselves).
	authGated := middleware.WithAuthGate([]string{
		"/api/v1/ping",
		"/api/v1/auth/login",
		"/api/v1/auth/register",
		"/api/v1/auth/refresh",
		"/api/v1/auth/logout",
		"/api/v1/auth/profiles",
		"/api/v1/auth/oauth/providers",
		"/api/v1/auth/oauth/github/start",
		"/api/v1/auth/oauth/github/callback",
		"/api/v1/auth/oauth/google/start",
		"/api/v1/auth/oauth/google/callback",
		"/api/markdown/collab", // WS: validates ?token= / Bearer / cookie itself
		"/api/v1/events",       // WS: validates ?token= / Bearer / cookie itself
		"/api/v1/radar/live",   // WS: radar live coordinates
		"/api/v1/prayers/daily",
		"/api/v1/prayers/categories",
		"/api/v1/prayers/service",
		"/api/v1/prayers/synaxarion",
		"/api/v1/prayers/synaxarion/",
		"/api/v1/prayers/typikon/",
		"/api/v1/prayers/paraklesis/",
		"/api/v1/prayers/horologion",
		"/api/v1/prayers/horologion/",
		"/api/v1/prayers/euchologion",
		"/api/v1/prayers/euchologion/",
		"/api/v1/prayers/lectionary",
		"/api/v1/prayers/lectionary/",
		"/api/v1/prayers/triodion",
		"/api/v1/prayers/triodion/",
		"/api/v1/prayers/pentecostarion",
		"/api/v1/prayers/pentecostarion/",
		"/api/v1/prayers/menaion",
		"/api/v1/prayers/menaion/",
		"/api/v1/prayers/octoechos",
		"/api/v1/prayers/octoechos/",
		"/api/v1/prayers/eothina",
		"/api/v1/prayers/canon",
		"/api/v1/prayers/canons",
		"/api/v1/prayers/psalter",
		"/api/v1/prayers/psalter/",
		"/api/v1/prayers/sacraments",
		"/api/v1/prayers/sacraments/",
		"/api/v1/prayers/scripture",
		"/api/v1/prayers/scripture/",
		"/api/v1/system/version",
		"/api/v1/system/updates/latest",
		"/api/v1/system/updates/releases",
		"/api/v1/system/updates/compatibility",
		"/api/v1/system/updates/download",
	}, mux)

	// Allow music stream/ytstream routes with either a valid JWT session (Bearer header /
	// HttpOnly cookie) OR a short-lived HMAC signature scoped strictly to the track ID.
	// Resolve, search, and lyrics always require full JWT auth via authGated.
	musicProtected := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if music.VerifySignedStreamRequest(r) {
			mux.ServeHTTP(w, r)
			return
		}
		authGated.ServeHTTP(w, r)
	})

	// Security headers + strict origin-allowlist CORS middleware
	handler := withSecurityHeaders(withCORS(musicProtected))

	// Funnel upstream: public traffic arrives here via Tailscale Funnel, so
	// password auth and self-registration are explicitly denied on this path.
	publicOnly := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/v1/auth/register" {
			http.Error(w, "Registration is invite-only (admin creates accounts)", http.StatusForbidden)
			return
		}
		if r.URL.Path == "/api/v1/auth/login" {
			http.Error(w, "Password login is disabled from the public internet (use OAuth)", http.StatusForbidden)
			return
		}
		handler.ServeHTTP(w, r)
	})
	go func() {
		if err := http.ListenAndServe("127.0.0.1:50052", publicOnly); err != nil {
			log.Printf("Funnel upstream listener error: %v", err)
		}
	}()

	port := ":50051"
	log.Printf("LifeOS Host Daemon starting background loop on port %s", port)

	// Start the Custom DDNS Updater routine
	go startCustomDDNSUpdater()

	// LIFEOS_LOCAL_ONLY=1 skips the embedded Tailscale listener.
	if os.Getenv("LIFEOS_LOCAL_ONLY") != "1" {
		if err := InitTailnet("lifeos-host", 50051, handler); err != nil {
			log.Printf("Tailnet init error: %v", err)
		}
	}

	// Enforce TLS 1.3 minimum when certificates are configured (tailscale cert / mkcert).
	certFile := os.Getenv("TLS_CERT_FILE")
	keyFile := os.Getenv("TLS_KEY_FILE")
	if certFile != "" && keyFile != "" {
		srv := &http.Server{
			Addr:    port,
			Handler: handler,
			TLSConfig: &tls.Config{
				MinVersion: tls.VersionTLS13,
			},
		}
		log.Printf("LifeOS Host Daemon serving TLS 1.3 on %s", port)
		if err := srv.ListenAndServeTLS(certFile, keyFile); err != nil {
			log.Fatalf("Host Daemon TLS execution failed: %v", err)
		}
		return
	}

	if err := http.ListenAndServe(port, handler); err != nil {
		log.Fatalf("Host Daemon execution failed: %v", err)
	}
}

func isAllowedOrigin(origin string) bool {
	if origin == "" {
		return false
	}
	if origin == "https://pds-laptop-old.husky-forel.ts.net" {
		return true
	}
	if extra := strings.TrimSpace(os.Getenv("CORS_ALLOWED_ORIGINS")); extra != "" {
		for _, allowed := range strings.Split(extra, ",") {
			if strings.TrimSpace(allowed) == origin {
				return true
			}
		}
	}
	u, err := url.Parse(origin)
	if err != nil {
		return false
	}
	if (u.Scheme == "http" || u.Scheme == "https") &&
		(u.Hostname() == "localhost" || u.Hostname() == "127.0.0.1") {
		return true
	}
	return false
}

// withSecurityHeaders sets baseline security headers (HSTS on HTTPS, nosniff, DENY framing).
func withSecurityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("X-Frame-Options", "DENY")
		if r.TLS != nil || strings.EqualFold(r.Header.Get("X-Forwarded-Proto"), "https") {
			w.Header().Set("Strict-Transport-Security", "max-age=31536000; includeSubDomains")
		}
		next.ServeHTTP(w, r)
	})
}

// withCORS echoes Access-Control-Allow-Origin only for explicitly allowed origins.
func withCORS(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		origin := r.Header.Get("Origin")
		w.Header().Add("Vary", "Origin")
		if isAllowedOrigin(origin) {
			w.Header().Set("Access-Control-Allow-Origin", origin)
			w.Header().Set("Access-Control-Allow-Credentials", "true")
			w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS, HEAD")
			w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type, Accept, Origin, Range, X-Requested-With, Cache-Control")
			w.Header().Set("Access-Control-Expose-Headers", "Content-Length, Content-Range, Accept-Ranges, Content-Type, X-Stream-Error")
			w.Header().Set("Access-Control-Max-Age", "86400")
		}

		if r.Method == http.MethodOptions {
			if isAllowedOrigin(origin) {
				w.WriteHeader(http.StatusNoContent)
			} else {
				w.WriteHeader(http.StatusForbidden)
			}
			return
		}

		next.ServeHTTP(w, r)
	})
}
