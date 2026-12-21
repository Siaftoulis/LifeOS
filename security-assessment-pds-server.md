# Security Assessment Report — PDS Server Music Stream Endpoint

Date: 2026-12-15
Status: Limited black-box assessment — completed to the extent possible without the server laptop or the Android device.
Fix status (2026-12-15): F3, F4, F5 fixed, deployed to `pds-laptop-old`, and checked live. F1, F2, F6 remain open.
Authorized by: the owner of the target infrastructure.

---

## 1. Executive summary

The hostname `pds-laptop-old.husky-forel.ts.net` and its API are reachable from the public internet **without Tailscale**. A cloud host that is not part of the owner's tailnet made ordinary HTTPS requests and received HTTP 200 responses from the daemon. The service is therefore published (consistent with Tailscale Funnel, as configured in the daemon code), not tailnet-only. DNS resolves the name to public IPv6 addresses in Tailscale's Funnel ingress range, and TLS presents a valid Let's Encrypt certificate for the hostname.

The stream endpoint works as a public proxy: for a valid video ID it returned `HTTP 200`, `Content-Type: audio/webm`, `Content-Length: 4281362`. All three tested `proxy` values (`true`, `false`, `maybe`) returned identical responses. Code review of `backend/host-daemon/internal/music/ytstream.go` shows that the endpoint **never reads the `proxy` parameter**; the player UI difference was a client-side effect. This is a behavior/documentation inconsistency, not a vulnerability.

The `/api/v1/music/*` routes are listed in the authentication allowlist in `backend/host-daemon/main.go`. Because the hostname is public, any internet user can call this stream proxy without authentication. This is stated as intended in the project rules (for no-auth web embeds), so it is reported as an accepted exposure for the owner to confirm, not as a confirmed vulnerability.

Invalid ID handling is generic (`HTTP 502`, plain text `Failed to fetch audio stream`, 29 bytes, header `X-Stream-Error: resolve-failed`). No stack trace, file path, or internal detail was observed.

No exploitation was attempted or demonstrated. No claim is made that the server is secure.

---

## 2. Scope and authorization

- Target: `https://pds-laptop-old.husky-forel.ts.net/api/v1/music/ytstream/stream?id=<id>&proxy=<value>` (GET/HEAD) and the hostname root `/` for the public-access question.
- Parameters tested: `id`, `proxy`.
- Only the owner's own hostname was contacted. No other hosts, subdomains, or third-party services were tested.
- Methods: one HEAD request per case, one TLS certificate inspection (single handshake), plus source-code review in this repository. No fuzzing, no high rate, no payloads, no SSRF tests.

## 3. Environment and testing limitations

- Requests were sent from a cloud Linux host (Buffy sandbox) that is **not on the owner's tailnet**. This gives a direct answer to the public-exposure question from an outside network. It does not replace the planned Android test with Tailscale disconnected; repeat that test to confirm from the owner's carrier network.
- No access to the server laptop was available, so `tailscale serve status`, `tailscale funnel status`, reverse-proxy config, firewall rules, and listening interfaces were not inspected.
- Playback was not verified in a browser.
- Only HEAD responses were inspected for the stream. Response bodies (audio bytes) were not downloaded.
- Findings based on source code reflect the repository state on branch `freebuff/6357254605065b432c73a03e`; the deployed binary may differ.

## 4. Findings table

| # | Finding | Severity | Confidence | Evidence | Status (2026-12-15) |
|---|---------|----------|------------|----------|---------------------|
| F1 | Hostname and API are publicly reachable without Tailscale (Funnel exposure). | Medium (informational if intended) | High | External host received HTTP 200 from the daemon; DNS resolves to Tailscale Funnel ingress IPv6 (`2a00:dd80:20::/48`). | Open — not changed |
| F2 | Music endpoints are unauthenticated and now publicly reachable. Anyone on the internet can use the stream proxy for arbitrary video IDs. | Medium | High | `main.go` auth allowlist includes `/api/v1/music/*`; public request returned 200 with audio. Project AGENTS.md states this is by design. | Open — not changed |
| F3 | `proxy` parameter is accepted but ignored; `true`, `false`, and `maybe` behave identically. No validation, no error. | Low (behavior consistency) | High | Identical HEAD responses (200, `audio/webm`, 4281362 bytes); `HandleYTStream` in `ytstream.go` never reads `proxy`. | **Fixed** — deployed and checked live |
| F4 | Upstream headers are copied verbatim to clients (`server: gvs 1.0`, `alt-svc`, `cache-control: private, max-age=20146`) and partly override the daemon's intended `no-store` headers. | Low | High | Observed response headers; `proxyLiveAudio` copies `resp.Header` after setting its own cache headers. | **Fixed** — deployed and checked live |
| F5 | Some error paths return raw `err.Error()` text to clients (`request-build-failed`, upstream network error). | Low (unverified) | Medium (code only) | `ytstream.go` lines in `proxyLiveAudio`; not triggered on the live service. | **Fixed in code** — deployed; those error paths were not triggered live |
| F6 | No HSTS, CSP, or frame-options header on the tested responses; CORS is `Access-Control-Allow-Origin: *` on all music responses. | Low / Info | High | Observed headers. CORS `*` is required for the web portal embed use case. | Open — not changed |

### Fix status (2026-12-15)

Code changes are in `backend/host-daemon/internal/music/ytstream.go`. They were built, deployed to `pds-laptop-old`, and the service was restarted. The old binary is kept on the server as `/usr/local/bin/lifeos-host-daemon.bak` for rollback.

- **F3 (fixed):** `serveYTStreamByID` now accepts only absent, `true`, or `false` for `proxy`. Any other value returns `HTTP 400` with `Invalid proxy parameter`. The stream stays always proxied, so existing clients that send `proxy=true` still work. Live check: `proxy=maybe` returned `HTTP/2 400`; `proxy=true`, `proxy=false`, and no `proxy` returned `HTTP/2 200` with the same audio headers.
- **F4 (fixed):** a new helper `copyUpstreamAudioHeaders` copies upstream headers except `Server`, `Via`, `Alt-Svc`, `Date`, `Set-Cookie`, cache headers (`Cache-Control`, `Pragma`, `Expires`), `Content-Type`, `Accept-Ranges`, and hop-by-hop headers. The daemon sets its own `Content-Type`, `Accept-Ranges`, and `no-store` cache headers. Live check: responses have no `server`, `alt-svc`, or upstream private cache header. `cache-control: no-cache, no-store, must-revalidate` is present.
- **F5 (fixed in code):** client-facing error responses now use fixed messages (`Failed to resolve audio stream`, `Stream request failed`, `Upstream stream unavailable`, `Failed to open cached audio`). Full error text goes to the server log only. Live check: `id=invalid123` returned `HTTP/2 502` with `Failed to fetch audio stream`. The `request-build-failed` and upstream network error paths were not triggered on the live service.
- **F1, F2, F6:** unchanged. Public exposure, the unauthenticated music allowlist, and missing security headers are still as observed.

## 5. Reproduction steps

All commands are single, low-impact requests.

1. Public reachability (from a host not on the tailnet):
   `curl -sSI "https://pds-laptop-old.husky-forel.ts.net/api/v1/music/ytstream/stream?id=wLaRG--hCTI&proxy=true"`
   Observed: `HTTP/2 200`, `content-type: audio/webm`, `content-length: 4281362`, `server: gvs 1.0`, `access-control-allow-origin: *`.
2. DNS and TLS:
   `getent hosts pds-laptop-old.husky-forel.ts.net` → `2a00:dd80:20::55`, `::873`, `::a8e`.
   `openssl s_client -connect pds-laptop-old.husky-forel.ts.net:443 -servername pds-laptop-old.husky-forel.ts.net` → subject `CN = pds-laptop-old.husky-forel.ts.net`, issuer Let's Encrypt `YE1`, valid `Dec 3 2026` to `Mar 3 2027`.
3. Proxy values: repeat step 1 with `proxy=false` and `proxy=maybe`. All three return the same status, type, and length.
4. Invalid ID: `curl -sSI "...stream?id=invalid123&proxy=true"` → `HTTP/2 502`, `content-type: text/plain; charset=utf-8`, `content-length: 29`, `x-stream-error: resolve-failed`. Body (per code): `Failed to fetch audio stream`.
5. Hostname root: `curl -sSI "https://pds-laptop-old.husky-forel.ts.net/"` → `HTTP/2 200`, `content-type: text/html; charset=utf-8`, `content-length: 1790`.

## 6. Actual observations vs expected secure behavior

| Area | Observed | Expected secure behavior |
|------|----------|--------------------------|
| Exposure | Public 200 from an external network | Tailnet-only if the intent is private access; documented and access-controlled if public |
| Auth | `/api/v1/music/*` needs no token, publicly reachable | Auth required for anything not intentionally public; rate limiting on a media proxy |
| `proxy` parameter | Ignored; same response for any value | Either documented as accepted values and validated, or removed from the API/UI contract |
| Invalid `id` | 502 generic plain text, no internals | Same; confirmed acceptable |
| Headers | No HSTS/CSP/frame options; upstream `Server` leaked | HSTS at least; do not forward upstream hop-by-hop/server headers |
| TLS | Valid cert for hostname | Correct. Browsers fail on the raw Tailscale IP because the certificate is hostname-bound — expected, not a finding |

## 7. Recommended remediation

1. Confirm intent for public exposure. If the service should be private, disable Funnel (`tailscale funnel 443 off` / check `tailscale funnel status`) and keep only Serve. If public access is intended, document it.
2. For public deployments, move `/api/v1/music/ytstream/*` behind authentication or add rate limiting and allowlisting at the Funnel/reverse-proxy layer. At minimum, consider removing the broad `/api/v1/music/*` wildcard from the auth allowlist and listing only the endpoints the web portal needs.
3. **Done** — Decide the `proxy` parameter contract. Either validate it (`true`/`false` only, return 400 otherwise) or remove it and update docs/client. Kept the parameter and added validation.
4. **Done** — In `proxyLiveAudio`, skip copying upstream `Server`, `Via`, `Alt-Svc`, and cache headers; keep the daemon's own cache headers.
5. **Done** — Replace `err.Error()` in client-facing error responses with fixed messages and log details server-side only.
6. **Open** — Add `Strict-Transport-Security` on the public listener.
7. **Partly done** — Run the planned server-side checks on the laptop: `tailscale funnel status`, `tailscale serve status`, `ss -ltnp`, firewall rules. Funnel and Serve status were checked during deployment. Listener and firewall checks were not done.

## 8. Negative results and unverified assumptions

- Negative: no stack trace, filesystem path, or credential leaked by the invalid-ID error.
- Negative: TLS on the hostname is valid and correctly named.
- Negative: no auth bypass was attempted or shown; the music routes are simply not gated by design.
- Unverified: actual audio playback in the browser.
- Unverified: whether the owner's Android browser still reaches the site with Tailscale off (expected yes, given the external result).
- Unverified: server-local config (Funnel vs. other reverse proxy). The response pattern and DNS strongly indicate Funnel, but this was not confirmed on the host.
- Verified on 2026-12-15: the binary deployed to `pds-laptop-old` was built from this branch, including the F3, F4, F5 fixes. The live checks above were run against the public URL after the restart.

## 9. Explicitly not tested

- No port scanning, host discovery, or subdomain enumeration.
- No high-rate, brute-force, or fuzzing tests.
- No injection payloads (command, SQL, template, path traversal).
- No SSRF tests. The target URL is derived from a YouTube ID resolver, not from user-supplied URLs; `redirect=true` exists in code but is outside the documented parameter scope and was not called.
- No tests against other `/api/v1/*` modules.
- No modification of any server configuration.
- No download of full media bodies; only HEAD metadata.
