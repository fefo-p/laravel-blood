# 13 — Despliegue

Este capítulo recorre el proceso de poner en producción una aplicación terminada de Laravel Bloodline en un servidor Linux con Nginx o Apache. Una aplicación de Laravel Bloodline se compila en un único ejecutable que contiene tus rutas, controladores, migraciones, vistas y CSS de Tailwind compilado. Habla HTTP en claro y no termina TLS por sí misma, por lo que un despliegue público debería situarse detrás de un proxy inverso que termine TLS (Nginx o Apache) en el mismo host.

## Cómo se ejecuta una aplicación desplegada

Compila una vez que tus comprobaciones pasen:

```bash
blood check
blood test
blood lint
blood build laravel.main -o myapp
```

El binario `myapp` lee estos archivos en relación con su **directorio de trabajo** en cada inicio:

| Ruta | Obligatoria | Propósito |
| --- | --- | --- |
| `myapp` | sí | Servidor de aplicación compilado (punto de entrada `public/index.blood`). |
| `.env` | sí | Configuración en tiempo de ejecución; mantenla con permisos `0600` y fuera del control de versiones. |
| `package.blood` | recomendada | Define el paquete y entry de la app; la versión de la app del pie de página viene de `APP_VERSION` en `.env`. |
| `docs/` | no | Solo lo lee el visor `/docs` en `local`/`testing`; en producción devuelve `404` de todos modos. |
| `storage/logs/` | sí | Directorio escribible para `storage/logs/laravel.log` (se crea cuando es necesario si el directorio padre es escribible). |
| Base de datos SQLite / archivos lateral | si `DB_CONNECTION=sqlite` | Ejemplo: `/var/lib/myapp/database.db` más `-wal`/`-shm`; la app los crea y aplica `chmod` `0600` al arrancar. |

`APP_HOST` y `APP_PORT` controlan el listener (predeterminado `127.0.0.1:8080`). Mantén la app enlazada a loopback cuando un proxy inverso se ejecute en la misma máquina; solo Nginx o Apache deberían aceptar tráfico desde internet. El binario no lee las cabeceras `X-Forwarded-*` para el enrutamiento, pero reenviarlas es una buena práctica para middleware futuro y registros de acceso.

Lista de verificación del `.env` de producción:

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

- `APP_ENV=production` deshabilita la salida de depuración y las rutas `/docs`, y el arranque rechaza un `APP_KEY` ausente, de marcador de posición, corto o trivialmente débil.
- Genera una clave nueva de al menos 32 bytes aleatorios con `openssl rand -base64 32` (opcionalmente con el prefijo `base64:`) o `laravel-blood -k .` desde la raíz de la app, y almacénala solo en el servidor.
- Establece `SESSION_SECURE=true` siempre que los usuarios accedan a la app por HTTPS, incluido cuando TLS termine en Nginx/Apache.
- El límite de peticiones del starter usa `RateLimiter.Cache` por defecto (contadores compartidos en base de datos entre procesos hijo de trabajo y reinicios); para varias instancias establece `RATE_LIMITER=redis` (o provee `RateLimiter.Redis`) o aplica límites en el borde (por ejemplo `limit_req` de Nginx). Confía solo en las IPs de tu proxy en `APP_TRUSTED_PROXIES` y solo habilita cabeceras reenviadas en `ThrottleConfig` cuando el peer sea de confianza; `X-Forwarded-For` se ignora por defecto.
- El starter sirve mediante `http.Exchange` con un `http.WorkerPool` acotado (`HTTP_WORKERS`, por defecto automático hasta 4 workers concurrentes) para que la E/S bloqueante del manejador (sleep, SQL lento, SMTP, HTTP saliente) se ejecute en procesos hijo de trabajo aislados sin bloquear el bucle de eventos HTTP. Mantén `HTTP_WORKERS` dentro de los recursos del host; `/health` sigue respondiendo mientras un manejador lento se ejecuta. Las peticiones de trabajo usan la misma configuración de `.env`/base de datos/Redis que el proceso servidor.
- Deja `CORS_ALLOWED_ORIGINS` vacío para denegar todas las llamadas de API de origen cruzado, o enumera los orígenes exactos del navegador autorizados a llamar a `/api/*`.
- Para `mysql` o `pgsql`, establece `DB_CONNECTION`, `DB_HOST`, `DB_PORT`, `DB_DATABASE`, `DB_USERNAME` y `DB_PASSWORD`; mantén los listeners de la base de datos privados y termina TLS en un proxy de confianza.

## Preparar el directorio de la versión

Crea un usuario del sistema dedicado y copia solo los archivos en tiempo de ejecución:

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

No necesitas enviar `app/`, `vendor/`, `resources/`, `tests/` ni las fuentes de `blood`: se compilan dentro del binario. Si usas SQLite, crea y da permisos al directorio de la base de datos una sola vez (la app crea el archivo de base de datos por sí misma con modo `0600`):

```bash
sudo install -d -m 700 -o myapp -g myapp /var/lib/myapp
```

## Ejecutar la app como servicio systemd

Crea `/etc/systemd/system/myapp.service`:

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

Inícialo y verifícalo localmente:

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now myapp
sudo systemctl status myapp
curl -fsS http://127.0.0.1:8080/health
```

Sigue los registros con `journalctl -u myapp -f`; las líneas de petición y los errores 5xx del manejador también se añaden como líneas JSON a `/srv/myapp/storage/logs/laravel.log`. Si SQLite vive dentro de `/srv/myapp` en lugar de `/var/lib/myapp`, añade `/srv/myapp` a `ReadWritePaths` para que la app pueda escribir la base de datos y sus archivos lateral.

## Nginx con un proxy inverso (recomendado)

Nginx termina TLS y dirige cada petición a la app en loopback. Instala primero un certificado (por ejemplo con `certbot certonly --nginx -d example.com -d www.example.com`) y ajusta las rutas del certificado y los valores de `server_name` para tu dominio.

Crea `/etc/nginx/sites-available/myapp` (o `/etc/nginx/conf.d/myapp.conf` en distribuciones sin `sites-available`):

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

Actívalo y recarga:

```bash
sudo ln -s /etc/nginx/sites-available/myapp /etc/nginx/sites-enabled/myapp
sudo nginx -t
sudo systemctl reload nginx
curl -fsS http://127.0.0.1:8080/health
curl -I https://example.com/
```

Como la app sirve `/health`, `/`, `/api/*` y el `/assets/app.css` incrustado por sí misma, no hay un `root` estático ni un grupo PHP-FPM separados que configurar. Nginx simplemente reenvía todo a `127.0.0.1:8080`; mantén ese puerto cerrado en tu firewall para que solo Nginx pueda acceder a él.

### Nginx detrás de otro balanceador de carga o CDN

Si un balanceador de carga en la nube o una CDN termina TLS antes de que el tráfico llegue a Nginx, ejecuta el mismo bloque de proxy en el puerto 80 dentro de una red privada (o mantén el 443 con el certificado de origen del proveedor) y pasa el esquema original:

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

Mantén `SESSION_SECURE=true` en `.env` en esta configuración porque los navegadores siguen hablando con la app por HTTPS a través del balanceador de carga.

### Nginx sin proxy inverso (servicio directo del binario)

Los binarios de Blood no son aplicaciones PHP ni FastCGI, por lo que Nginx no tiene un módulo que pueda ejecutar la app directamente; cualquier despliegue de Nginx delante de la app es un proxy inverso. Si no quieres un proxy inverso en absoluto (por ejemplo, una red privada o un balanceador de carga externo que reenvía al host), omite Nginx y expón directamente el servidor HTTP propio de la app.

Para el puerto 80 sin ejecutar como root, da al servicio la capacidad de enlace y enlaza todas las interfaces:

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

Establece `APP_PORT=8080` en su lugar si solo lo expones en una interfaz privada o detrás de un balanceador de carga externo. Este modo habla solo HTTP en claro: restringe el acceso con un firewall o grupo de seguridad, nunca lo expongas directamente a internet sin TLS y termina TLS en el balanceador de carga/CDN cuando haya uno.

## Apache con un proxy inverso

Apache usa `mod_proxy` y `mod_proxy_http` del mismo modo que Nginx usa `proxy_pass`: Apache termina TLS y reenvía las peticiones a la app en `127.0.0.1:8080`. Apache tampoco puede ejecutar un binario de Blood directamente, por lo que el modo directo del binario anterior es la única alternativa sin Apache.

Instala/habilita los módulos (los nombres de paquete varían según la distribución):

```bash
# Debian/Ubuntu
sudo apt install apache2
sudo a2enmod proxy proxy_http ssl headers
# RHEL/Alma/Rocky
sudo dnf install httpd mod_ssl
```

Crea `/etc/apache2/sites-available/myapp.conf` en Debian/Ubuntu (o `/etc/httpd/conf.d/myapp.conf` en sistemas de la familia RHEL):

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

Habilítalo, pruébalo y recarga:

```bash
sudo a2ensite myapp
sudo apachectl configtest
sudo systemctl reload apache2
curl -I https://example.com/
```

En sistemas de la familia RHEL, SELinux bloquea por defecto las conexiones salientes de Apache; permite que el proxy llegue a la app:

```bash
sudo setsebool -P httpd_can_network_connect 1
sudo httpd -t
sudo systemctl reload httpd
```

Si Apache está detrás de un balanceador de carga externo, usa `RequestHeader set X-Forwarded-Proto "%{HTTP:X-Forwarded-Proto}s"` cuando el borde envíe esa cabecera, o deja el valor `https` fijo cuando Apache sea el borde TLS.

## Antes de salir a producción

- **TLS**: obtén un certificado de confianza para tu dominio, redirige HTTP a HTTPS y envía `Strict-Transport-Security` desde Nginx/Apache. La app solo habla HTTP en claro; los adaptadores de MySQL/PostgreSQL también necesitan redes privadas o un proxy que termine TLS.
- **Secretos y permisos**: `.env` tiene permisos `0600` y pertenece al usuario del servicio; el archivo SQLite y los archivos lateral `-wal`/`-shm` tienen permisos `0600` en un directorio `0700`. Nunca confirmes `.env`.
- **Documentación y depuración**: mantén `APP_ENV=production` y `APP_DEBUG=false`; las rutas `/docs` no se registran en producción y la página de inicio oculta el botón de documentación.
- **Cabeceras de seguridad**: el framework añade `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy` y `Cache-Control: no-store` en HTML. El starter añade también una `Content-Security-Policy` estricta del mismo origen (con hashes para sus scripts en línea del layout) y `Strict-Transport-Security: max-age=31536000; includeSubDomains`; actualiza `SecurityHeadersConfig` (`with_csp`, `with_script_hash`, `with_script_nonce`) al añadir scripts en línea u orígenes externos. Si Nginx/Apache también añaden HSTS/CSP, evita cabeceras duplicadas eligiendo una sola capa.
- **Comprobaciones de estado y registros**: apunta tu monitor de disponibilidad a `/health` (o `/api/health`); mantén `storage/logs/` en un volumen con rotación o en el journal de systemd, ya que `Log.File` no tiene rotación integrada. Los registros no contienen secretos de sesión, pero trátalos como datos operativos.
- **Copias de seguridad**: haz copias de seguridad del archivo SQLite (o de la base de datos del servidor) y de `.env`; para restablecer una base de datos local de prueba, elimina `database/database.db*` después de detener el servicio.
- **Actualizaciones**: compila el nuevo binario con `blood build laravel.main -o myapp`, haz una copia de seguridad de la base de datos, detén el servicio, sustituye `/srv/myapp/myapp` e inícialo de nuevo. Las migraciones pendientes se ejecutan automáticamente al arrancar mediante `Migrator.up`; nunca edites archivos de migración ya publicados porque una deriva de checksum hace fallar el arranque con `sql.Error.MigrationMismatch`.
- **Solución de problemas**: si el servicio sale inmediatamente, ejecuta `journalctl -u myapp -n 50`; un `APP_KEY` de marcador de posición, corto o trivialmente débil fuera de `local`/`testing` hace fallar el arranque por diseño. Si Nginx/Apache responde `502 Bad Gateway`, confirma que `curl -fsS http://127.0.0.1:8080/health` funcione y revisa la configuración de SELinux/firewall.

Anterior: [Capítulo 12 — Patrones avanzados y puesta en producción](12-advanced-openapi-inertia-deployment.md) · [Índice de documentación](README.md)
