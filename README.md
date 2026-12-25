# Classical Backend — Dart Frog (AOT)

Production Dart Frog backend serving as a **100% drop-in replacement** for the legacy Node.js/Express backend (`new_backend`) with zero changes required in the Flutter mobile app (`products_purchase_sell`) or Flutter web admin panel (`admin_panel`).

## Key Capabilities

- **Full API Parity (179 mounted routes):** Identical routes, HTTP methods, request body/query/path parameters, status codes, and JSON response envelopes across:
  - `/api/admin/*`, `/api/user/*`, `/api/products/*` (with `/api/product/*` aliases), `/api/chat/*`, `/api/support/*`, `/api/home/*`, `/api/otp/*`, `/api/feedback/*` & `/api/feature-request/*` (including verbatim `PUT .../feature-requests:id`), `/api/app-version/*`, `/api/app-guide-video/*`, `/api/about-us`, `/api/brands/*`, `/api/location/*`, `/api/chat-report/*`
- **Auth, Session & Account State Middleware** (`lib/core/auth/auth_middleware.dart`):
  - Enforces JWT signature + expiry, `tokenVersion` (`401 TOKEN_EXPIRED`), single-device `sessionToken` with Redis cache + DB re-fetch (`401 SESSION_INVALID`, skipped on `/logout`), `isDeleted` (`403 ACCOUNT_DELETED`), and `isActive: false` (`423 ACCOUNT_LOCKED`).
  - Immediate cache invalidation on `POST /api/user/logout`.
- **RBAC Enforcement** (`lib/core/auth/permission_middleware.dart`):
  - Centralized `requireSuperadmin`, `requireRead`, `requireWrite`, and `requireAssignPin` checks against `adminpermissions`.
- **Production Rate Limiting** (`lib/core/middleware/rate_limit.dart`):
  - Distributed Redis-backed fixed-window rate limiters (`globalApi`, `auth`, `otp`) with proxy-aware IP extraction (`CF-Connecting-IP` → `X-Forwarded-For` → socket IP), `RateLimit-*` / `Retry-After` headers, and fail-open resilience if Redis blips.
- **Socket.IO v4 / Engine.IO v4 Adapter** (`routes/socket.io/index.dart`, `lib/services/socketio_adapter.dart`):
  - Supports HTTP long-polling and WebSocket transport upgrades, ping/pong keepalive, `40`/`41`/`42`/`43` frames, JWT auth, room/presence events, DB status updates, and ImageKit URL signing.
  - Existing raw `/ws` endpoint remains intact.
- **Non-Blocking Fail-Safe FCM HTTP v1** (`lib/services/fcm_service.dart`):
  - Exchanges Google Service Account RS256 JWT for cached OAuth2 Bearer tokens. All async sends run fire-and-forget with strict timeouts so FCM errors never block or fail user API requests.
- **Hardened Static File Serving** (`routes/public/[...path].dart`):
  - Serves `/public/**` with path-traversal protection, MIME detection, and `Cache-Control` headers.
- **Centralized Nested Route Dispatch** (`routes/api/_middleware.dart`):
  - Prevents Dart Frog `Router.mount()` shadowing on nested dynamic routes and handles camelCase/kebab-case alias collisions (`getProduct`, `requestOtp`).

---

## Project Structure

```text
dart_frog_backend/
├── Dockerfile                  # Multi-stage AOT native binary build
├── .dockerignore
├── routes/
│   ├── _middleware.dart        # Global CORS, DI, error handler
│   ├── health.dart             # GET /health
│   ├── ws.dart                 # Legacy raw WebSocket endpoint
│   ├── socket.io/index.dart    # Engine.IO v4 / Socket.IO v4 endpoint
│   ├── public/[...path].dart   # Hardened static file server
│   └── api/
│       ├── _middleware.dart    # Rate limiter, typo rewrite, nested route dispatch
│       ├── admin/              # 73 admin routes (incl. RBAC, audit logs, metadata)
│       ├── user/               # 24 user routes (auth, profile, OTP, reports, ratings)
│       ├── products/           # 23 canonical product routes (+ /api/product/ aliases)
│       ├── chat/               # 11 chat routes
│       ├── support/            # 8 support chat routes
│       ├── home/               # 9 home & banner scheduling routes
│       ├── otp/                # Password reset / OTP routes
│       ├── feedback/           # Feature request routes (+ /api/feature-request/ aliases)
│       ├── app-version/        # App version CRUD
│       ├── app-guide-video/    # Guide video management
│       ├── about-us/           # About Us CRUD
│       ├── brands/             # Brand & model lookup
│       ├── location/           # Location lookup
│       └── chat-report/        # Chat reporting
└── lib/
    ├── core/                   # Env, MongoDB, Redis, Crypto, JWT, Auth, RBAC, RateLimit
    ├── models/                 # Strongly-typed MongoDB models
    ├── repositories/           # Data access layer
    └── services/               # Business logic, FCM, ImageKit, Email, Socket.IO v4
```

---

## Environment Variables

Create a `.env` file (never commit secrets):

```env
# App & Server
APP_NAME=JP
NODE_ENV=prod
PORT=8080
UPLOADS_ROOT=/app/public

# Database (use the SAME MongoDB & Redis as Node.js for seamless cutover)
MONGODB_URL=mongodb+srv://<user>:<password>@<cluster>/<db>?authSource=admin
MONGODB_URL_DEV=mongodb+srv://<user>:<password>@<cluster>/<staging_db>?authSource=admin
REDIS_URL=redis://localhost:6379

# Security (MUST match Node.js values so existing tokens & passwords stay valid)
JWT_SECRET=<same-as-node>
ENCRYPTION_KEY=<64-hex-chars-same-as-node>
PASSWORD_PEPPER=<64-hex-chars-same-as-node>

# Rate Limits (optional overrides)
RATE_LIMIT_GLOBAL_MAX=300
RATE_LIMIT_GLOBAL_WINDOW_SEC=60
RATE_LIMIT_AUTH_MAX=20
RATE_LIMIT_AUTH_WINDOW_SEC=900
RATE_LIMIT_OTP_MAX=10
RATE_LIMIT_OTP_WINDOW_SEC=600

# ImageKit CDN
IMAGEKIT_PUBLIC_KEY=<key>
IMAGEKIT_PRIVATE_KEY=<key>
IMAGEKIT_URL_ENDPOINT=https://ik.imagekit.io/<id>

# Email (SMTP)
EMAIL_SERVICE=gmail
EMAIL_USER=<sender@domain.com>
EMAIL_PASS=<app-password>

# Firebase Cloud Messaging (HTTP v1 OAuth2)
FIREBASE_PROJECT_ID=<project-id>
FIREBASE_CLIENT_EMAIL=<service-account@project.iam.gserviceaccount.com>
FIREBASE_PRIVATE_KEY="-----BEGIN PRIVATE KEY-----\n...\n-----END PRIVATE KEY-----\n"

# Optional TLS / local override helpers
# MONGO_TLS_CA_FILE=/etc/ssl/cert.pem
# MONGO_URI_OVERRIDE=mongodb://<creds>@host1:27017,host2:27017/<db>?tls=true&replicaSet=<rs>&authSource=admin
```

---

## Local Development

```bash
cd dart_frog_backend
dart pub get
dart_frog dev --port 8080
```

Verify health:

```bash
curl -i http://localhost:8080/health
```

### Troubleshooting macOS Atlas TLS (`CERTIFICATE_VERIFY_FAILED`)
If a local proxy overrides `SSL_CERT_FILE` on macOS, `mongo_dart`'s SRV/DNS-over-HTTPS lookup may fail certificate verification. Run with the system CA bundle and direct replica hosts:

```bash
MONGO_URI_OVERRIDE="mongodb://<creds>@<shard-0>:27017,<shard-1>:27017,<shard-2>:27017/<db>?tls=true&replicaSet=<rs>&authSource=admin" \
MONGO_TLS_CA_FILE=/etc/ssl/cert.pem \
PORT=8080 \
dart .dart_frog/server.dart
```

*(Production Linux containers using `Dockerfile` include `ca-certificates` and connect directly via `MONGODB_URL` with no overrides needed.)*

---

## Production Deployment

### Option 1: Docker (Recommended)

The included multi-stage [Dockerfile](file:///Users/bhavnika/Desktop/classical/dart_frog_backend/Dockerfile) compiles an **AOT native binary** into a minimal `debian:bookworm-slim` image running as non-root `appuser` with a built-in `/health` check.

1. **Build the image:**
   ```bash
   cd dart_frog_backend
   docker build -t classical-dart-frog:latest .
   ```

2. **Run with your production env file:**
   ```bash
   docker run -d \
     --name classical-api \
     --restart unless-stopped \
     --env-file /etc/classical/prod.env \
     -p 8080:8080 \
     -v /var/data/classical/public:/app/public \
     classical-dart-frog:latest
   ```

3. **Verify health & logs:**
   ```bash
   docker ps --filter name=classical-api
   curl -fsS http://127.0.0.1:8080/health
   docker logs -f --tail 100 classical-api
   ```

### Option 2: Direct AOT Binary on VPS (systemd)

1. **Compile native executable:**
   ```bash
   cd dart_frog_backend
   dart pub get
   dart_frog build
   cd build && dart pub get
   dart compile exe bin/server.dart -o /opt/classical/server
   ```

2. **Create `/etc/systemd/system/classical-dart.service`:**
   ```ini
   [Unit]
   Description=Classical Dart Frog Backend
   After=network.target redis-server.service

   [Service]
   Type=simple
   User=www-data
   WorkingDirectory=/opt/classical
   EnvironmentFile=/etc/classical/prod.env
   ExecStart=/opt/classical/server
   Restart=always
   RestartSec=3
   LimitNOFILE=65536

   [Install]
   WantedBy=multi-user.target
   ```

3. **Enable and start:**
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl enable --now classical-dart
   sudo systemctl status classical-dart
   ```

### Nginx Reverse Proxy (HTTP + Socket.IO WebSocket Upgrade)

```nginx
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 443 ssl http2;
    server_name api.bhavnika.shop;

    ssl_certificate     /etc/letsencrypt/live/api.bhavnika.shop/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/api.bhavnika.shop/privkey.pem;

    client_max_body_size 25m;

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;

        # Required for Socket.IO v4 / WebSocket upgrade
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_read_timeout 120s;
        proxy_send_timeout 120s;
    }
}
```

Reload Nginx:

```bash
sudo nginx -t && sudo systemctl reload nginx
```

---

## Branch & Release Workflow

- `staging` → staging deployments (`staging.api.bhavnika.shop`)
- `main` → production deployments (`api.bhavnika.shop`)

Typical release flow:

```bash
git checkout staging
# deploy & smoke-test staging
git checkout main
git merge --ff-only staging
git push origin main staging
```

### Zero-Downtime Cutover Checklist
1. Confirm `JWT_SECRET`, `ENCRYPTION_KEY`, `PASSWORD_PEPPER`, `MONGODB_URL`, and `REDIS_URL` match `new_backend` verbatim.
2. Start Dart Frog on port `8080` and verify `GET /health` returns `200 OK`.
3. Verify Socket.IO v4 handshake:
   ```bash
   curl -fsS "https://staging.api.bhavnika.shop/socket.io/?EIO=4&transport=polling"
   # Expected: 0{"sid":"...","upgrades":["websocket"],"pingInterval":25000,...}
   ```
4. Smoke-test login, logout session invalidation (`401 SESSION_INVALID`), product feed/filter, chat/support messages, and admin panel CRUD.
5. Switch Nginx upstream to Dart Frog (keep Node.js container on standby briefly for instant rollback).

---

## Testing & Verification

```bash
# Static analysis (must report 0 errors)
dart analyze lib/ routes/

# Unit / widget tests
dart test
```

For side-by-side parity testing against Node.js (`:3000`), run `python3 master_parity_test.py` from the repository root with both servers pointing to the same staging MongoDB database.
