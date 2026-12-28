# LifeOS PO Token Provider (`bgutil-pot`)

Runs a loopback-only HTTP server on `127.0.0.1:4416` consumed by the Go host daemon's `GET /api/v1/music/po-token` endpoint (`POT_PROVIDER_URL`, default `http://127.0.0.1:4416`).

## Verified API Schema (`jim60105/bgutil-ytdlp-pot-provider-rs` v0.8.1)

- `POST /get_pot`
  - Request JSON: `{"content_binding":"<videoId|visitorData>","bypass_cache":false}`
  - Note: deprecated fields `visitor_data` and `data_sync_id` are rejected with HTTP 400 by the server middleware.
  - Response JSON: `{"poToken":"...","contentBinding":"...","expiresAt":"<ISO-8601 UTC>"}`
- `GET /ping` -> `{"server_uptime": <u64>, "version": "..."}`
- `POST /invalidate_caches` -> `204 No Content`

## Option A (Recommended): Native Rust Binary via systemd (`pds-laptop-old`)

```bash
curl -fsSL https://github.com/jim60105/bgutil-ytdlp-pot-provider-rs/releases/download/v0.8.1/bgutil-pot-linux-x86_64 \
  -o /usr/local/bin/bgutil-pot
chmod +x /usr/local/bin/bgutil-pot
sudo cp bgutil-pot.service /etc/systemd/system/bgutil-pot.service
sudo systemctl daemon-reload
sudo systemctl enable --now bgutil-pot
curl -s http://127.0.0.1:4416/ping
```

## Option B (Fallback): Docker Compose

```bash
docker compose up -d
curl -s http://127.0.0.1:4416/ping
```

## Host Daemon Integration

Set `POT_PROVIDER_URL=http://127.0.0.1:4416` in the `lifeos-host-daemon` systemd service environment (optional since `http://127.0.0.1:4416` is the default). Never expose port `4416` outside loopback.
