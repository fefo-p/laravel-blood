# 13 — Deploy

This chapter walks through shipping a finished Laravel Bloodline application to a Linux server with Nginx or Apache. A Laravel Bloodline app compiles into a single executable that contains your routes, controllers, migrations, views, and compiled Tailwind CSS. It speaks plain HTTP and does not terminate TLS itself, so a public deployment should sit behind a TLS-terminating reverse proxy (Nginx or Apache) on the same host.

## How a deployed app runs

Build once your checks pass:

```bash
blood check
blood test
blood lint
blood build laravel.main -o myapp
```

The `myapp` binary reads these files relative to its **working directory** on every start:

| Path | Required | Purpose |
| --- | --- | --- |
| `myapp` | yes | Compiled application server (`public/index.blood` entrypoint). |
| `.env` | yes | Runtime configuration; keep it `0600` and out of version control. |
| `package.blood` | recommended | Defines the app package and entry; the footer app version comes from `APP_VERSION` in `.env`. |
| `docs/` | no | Only read by the `/docs` viewer in `local`/`testing`; production returns `404` anyway. |
| `storage/logs/` | yes | Writable directory for `storage/logs/laravel.log` (created on demand if the parent is writable). |
| SQLite database / sidecars | if `DB_CONNECTION=sqlite` | Example: `/var/lib/myapp/database.db` plus `-wal`/`-shm`; the app creates and `chmod`s them `0600` on boot. |

`APP_HOST` and `APP_PORT` control the listener (default `127.0.0.1:8080`). Keep the app bound to loopback when a reverse proxy runs on the same machine; only Nginx or Apache should accept traffic from the internet. The binary does not read `X-Forwarded-*` headers for routing, but forwarding them is good practice for future middleware and access logs.

Production `.env` checklist:

```env
APP_NAME="My App"
APP_ENV=production
APP_DEBUG=false
APP_KEY=<generate with: openssl rand -base64 32 or laravel-blood -k .>
APP_HOST=127.0.0.1
APP_PORT=8080
SESSION_COOKIE=laravel_session
SESSION_LIFETIME=86400
SESSION_SECURE=true
SESSION_SAME_SITE=Lax
RATE_LIMIT_PER_MINUTE=120
CORS_ALLOWED_ORIGINS=https://app.example.com
DB_CONNECTION=sqlite
DB_DATABASE=/var/lib/myapp/database.db
```

- `APP_ENV=production` disables debug output and the `/docs` routes, and boot refuses a missing, placeholder, short, or trivially weak `APP_KEY`.
- Generate a fresh key of at least 32 random bytes with `openssl rand -base64 32` (optionally prefix the output with `base64:`) or `laravel-blood -k .` from the app root, and store it only on the server.
- Set `SESSION_SECURE=true` whenever users reach the app over HTTPS, including when TLS terminates at Nginx/Apache.
- Rate limiting in the starter defaults to `RateLimiter.Cache` (database-backed shared counters across worker child processes/restarts); for multi-instance deployments set `RATE_LIMITER=redis` (or provide `RateLimiter.Redis`) or enforce limits at the edge (for example Nginx `limit_req`). Trust only your proxy IPs in `APP_TRUSTED_PROXIES` and only enable forwarded headers for `ThrottleConfig` when the peer is trusted; `X-Forwarded-For` is ignored by default.
- The starter serves through `http.Exchange` with a bounded `http.WorkerPool` (`HTTP_WORKERS`, default auto up to 4 concurrent workers) so blocking handler I/O (sleep, slow SQL, SMTP, outbound HTTP) runs in isolated worker child processes instead of stalling the HTTP event loop. Keep `HTTP_WORKERS` within host resources; health checks remain responsive while a slow handler runs. Worker requests run with the same `.env`/database/Redis configuration as the server process.
- Leave `CORS_ALLOWED_ORIGINS` empty to deny all cross-origin API calls, or list exact browser origins allowed to call `/api/*`.
- For `mysql` or `pgsql`, set `DB_CONNECTION`, `DB_HOST`, `DB_PORT`, `DB_DATABASE`, `DB_USERNAME`, and `DB_PASSWORD`; keep database listeners private and terminate TLS at a trusted proxy.

## Prepare the release directory

Create a dedicated system user and copy only the runtime files:

```bash
sudo useradd --system --no-create-home --shell /usr/sbin/nologin myapp
sudo install -d -o myapp -g myapp /srv/myapp /srv/myapp/storage/logs
sudo install -d -o myapp -g myapp /var/lib/myapp
sudo install -m 755 -o myapp -g myapp myapp /srv/myapp/myapp
sudo install -m 600 -o myapp -g myapp .env /srv/myapp/.env
sudo install -m 644 -o myapp -g myapp package.blood /srv/myapp/package.blood
sudo cp -r docs /srv/myapp/docs
sudo chown -R myapp:myapp /srv/myapp
```

You do not need to ship `app/`, `vendor/`, `resources/`, `tests/`, or `blood` sources: they are compiled into the binary. If you use SQLite, create and permission the database directory once (the app creates the database file itself with mode `0600`):

```bash
sudo install -d -m 700 -o myapp -g myapp /var/lib/myapp
```

## Run the app as a systemd service

Create `/etc/systemd/system/myapp.service`:

```ini
[Unit]
Description=Laravel Bloodline app
After=network.target

[Service]
Type=simple
User=myapp
Group=myapp
WorkingDirectory=/srv/myapp
ExecStart=/srv/myapp/myapp
Restart=on-failure
RestartSec=2
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=true
ReadWritePaths=/srv/myapp/storage /var/lib/myapp

[Install]
WantedBy=multi-user.target
```

Start and verify it locally:

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now myapp
sudo systemctl status myapp
curl -fsS http://127.0.0.1:8080/health
```

Follow logs with `journalctl -u myapp -f`; request lines and 5xx handler errors are also appended as JSON lines to `/srv/myapp/storage/logs/laravel.log`. If SQLite lives inside `/srv/myapp` instead of `/var/lib/myapp`, add `/srv/myapp` to `ReadWritePaths` so the app can write the database and its sidecars.

## Nginx with a reverse proxy (recommended)

Nginx terminates TLS and proxies every request to the app on loopback. Install a certificate first (for example with `certbot certonly --nginx -d example.com -d www.example.com`) and adjust the certificate paths and `server_name` values for your domain.

Create `/etc/nginx/sites-available/myapp` (or `/etc/nginx/conf.d/myapp.conf` on distributions without `sites-available`):

```nginx
# /etc/nginx/sites-available/myapp
server {
    listen 80;
    listen [::]:80;
    server_name example.com www.example.com;

    return 301 https://$host$request_uri;
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    # Nginx 1.25+: add `http2 on;` here. Older versions: `listen 443 ssl http2;`
    server_name example.com www.example.com;

    ssl_certificate /etc/letsencrypt/live/example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/example.com/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers off;

    # HSTS belongs at the TLS edge; the app already sends its own baseline headers.
    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
    client_max_body_size 10m;

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
        proxy_read_timeout 60s;
    }
}
```

Enable it and reload:

```bash
sudo ln -s /etc/nginx/sites-available/myapp /etc/nginx/sites-enabled/myapp
sudo nginx -t
sudo systemctl reload nginx
curl -fsS http://127.0.0.1:8080/health
curl -I https://example.com/
```

Because the app serves `/health`, `/`, `/api/*`, and the embedded `/assets/app.css` itself, there is no separate static `root` or PHP-FPM pool to configure. Nginx simply forwards everything to `127.0.0.1:8080`; keep that port closed in your firewall so only Nginx can reach it.

### Nginx behind another load balancer or CDN

If a cloud load balancer or CDN terminates TLS before traffic reaches Nginx, run the same proxy block on port 80 inside a private network (or keep 443 with the provider's origin certificate) and pass the original scheme through:

```nginx
server {
    listen 80;
    server_name example.com www.example.com;

    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
    }
}
```

Keep `SESSION_SECURE=true` in `.env` in this setup because browsers still talk to the app over HTTPS through the load balancer.

### Nginx without a reverse proxy (direct binary serving)

Blood binaries are not PHP or FastCGI applications, so Nginx has no module that can execute the app directly; any Nginx deployment in front of the app is a reverse proxy. If you do not want a reverse proxy at all (for example, a private network or an external load balancer forwarding to the host), skip Nginx and expose the app's own HTTP server directly.

For port 80 without running as root, give the service the bind capability and bind all interfaces:

```ini
[Service]
User=myapp
Group=myapp
WorkingDirectory=/srv/myapp
ExecStart=/srv/myapp/myapp
Restart=on-failure
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
ReadWritePaths=/srv/myapp/storage /var/lib/myapp
```

```env
APP_ENV=production
APP_DEBUG=false
APP_HOST=0.0.0.0
APP_PORT=80
SESSION_SECURE=true
```

Set `APP_PORT=8080` instead if you only expose it on a private interface or behind an external load balancer. This mode speaks plain HTTP only: restrict access with a firewall or security group, never expose it directly to the public internet without TLS, and terminate TLS at the load balancer/CDN when one is present.

## Apache with a reverse proxy

Apache uses `mod_proxy` and `mod_proxy_http` in the same way Nginx uses `proxy_pass`: Apache terminates TLS and forwards requests to the app on `127.0.0.1:8080`. Apache also cannot execute a Blood binary directly, so the direct-binary mode above is the only Apache-free alternative.

Install/enable the modules (the package names differ by distribution):

```bash
# Debian/Ubuntu
sudo apt install apache2
sudo a2enmod proxy proxy_http ssl headers
# RHEL/Alma/Rocky
sudo dnf install httpd mod_ssl
```

Create `/etc/apache2/sites-available/myapp.conf` on Debian/Ubuntu (or `/etc/httpd/conf.d/myapp.conf` on RHEL-family systems):

```apache
# Debian/Ubuntu: /etc/apache2/sites-available/myapp.conf
# RHEL/Alma/Rocky: /etc/httpd/conf.d/myapp.conf
<VirtualHost *:80>
    ServerName example.com
    ServerAlias www.example.com
    Redirect permanent / https://example.com/
</VirtualHost>

<VirtualHost *:443>
    ServerName example.com
    ServerAlias www.example.com

    SSLEngine on
    SSLCertificateFile /etc/letsencrypt/live/example.com/fullchain.pem
    SSLCertificateKeyFile /etc/letsencrypt/live/example.com/privkey.pem

    ProxyPreserveHost On
    ProxyPass / http://127.0.0.1:8080/ retry=0
    ProxyPassReverse / http://127.0.0.1:8080/
    RequestHeader set X-Forwarded-Proto "https"
    ProxyTimeout 60

    Header always set Strict-Transport-Security "max-age=31536000; includeSubDomains"
    LimitRequestBody 10485760
</VirtualHost>
```

Enable, test, and reload:

```bash
sudo a2ensite myapp
sudo apachectl configtest
sudo systemctl reload apache2
curl -I https://example.com/
```

On RHEL-family systems SELinux blocks outbound connections from Apache by default; allow the proxy to reach the app:

```bash
sudo setsebool -P httpd_can_network_connect 1
sudo httpd -t
sudo systemctl reload httpd
```

If Apache is behind an external load balancer, use `RequestHeader set X-Forwarded-Proto "%{HTTP:X-Forwarded-Proto}s"` when the edge sends that header, or leave the hardcoded `https` value when Apache is the TLS edge.

## Before you go live

- **TLS**: obtain a trusted certificate for your domain, redirect HTTP to HTTPS, and send `Strict-Transport-Security` from Nginx/Apache. The app itself only speaks plain HTTP; MySQL/PostgreSQL adapters need private networking or a TLS-terminating proxy too.
- **Secrets and permissions**: `.env` is `0600` owned by the service user; the SQLite file and `-wal`/`-shm` sidecars are `0600` in a `0700` directory. Never commit `.env`.
- **Docs and debug**: keep `APP_ENV=production` and `APP_DEBUG=false`; `/docs` routes are not registered in production and the landing page hides the docs button.
- **Security headers**: the framework adds `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy`, and `Cache-Control: no-store` on HTML. The starter also adds a strict same-origin `Content-Security-Policy` (with hashes for its inline layout scripts) and `Strict-Transport-Security: max-age=31536000; includeSubDomains`; update `SecurityHeadersConfig` (`with_csp`, `with_script_hash`, `with_script_nonce`) when you add inline scripts or external origins. If Nginx/Apache also add HSTS/CSP, avoid duplicate headers by choosing one layer.
- **Health checks and logs**: point liveness at `/health` (or `/api/health`) and readiness at `/ready` (or `/api/ready`); keep `storage/logs/` on a rotating volume or systemd journal since `Log.File` has no built-in rotation. Logs contain no session secrets, but treat them as operational data.
- **Backups**: back up the SQLite file (or server database) and `.env`; to reset a local test database, delete `database/database.db*` after stopping the service.
- **Updates**: build the new binary with `blood build laravel.main -o myapp`, back up the database, stop the service, replace `/srv/myapp/myapp`, and start it again. Pending migrations run automatically on boot through `Migrator.up`; never edit released migration files because checksum drift fails boot with `sql.Error.MigrationMismatch`.
- **Troubleshooting**: if the service exits immediately, run `journalctl -u myapp -n 50`; a placeholder, short, or trivially weak `APP_KEY` outside `local`/`testing` fails boot by design. If Nginx/Apache answers `502 Bad Gateway`, confirm `curl -fsS http://127.0.0.1:8080/health` works and check SELinux/firewall settings.

Previous: [Chapter 12 — Advanced patterns and shipping](12-advanced-openapi-inertia-deployment.md) · [Docs index](README.md)
