# 17 — Páginas de demostración interactivas

La guía incluye cuatro páginas de demostración interactivas dentro del visor de docs. Solo están disponibles donde lo están los docs (`APP_ENV=local` o `testing`); fuera de esos entornos las rutas no se registran y responden `404`.

Cada página muestra la configuración efectiva que usará (correo, cola, despachador de eventos, canales de notificación y destino del log), muestra un formulario o botón protegido con CSRF, redirige con un mensaje flash y escribe líneas en el log de la aplicación (`storage/logs/laravel.log` con `blood run`, o `Log.Memory` en pruebas). Las acciones de correo, evento y correo encolado registran en `info`; la demo de notificación registra en el nivel de la notificación enviada (`warning`/`error` se mapean al mismo nivel de log, `info`/`success` a `info`), de modo que `LOG_LEVEL=warn` mantiene visibles las notificaciones warning y error.

- [Enviar un correo](/docs/es/demo/mail) — envía un mensaje directamente con `laravel.Mail` mediante `Mail.Configured` (`MAIL_MAILER=log|smtp`, `MAIL_HOST`, `MAIL_PORT`, `MAIL_ENCRYPTION`, `MAIL_FROM_ADDRESS`, ...). Los secretos se muestran solo como definidos o sin definir, nunca su valor.
- [Encolar un evento](/docs/es/demo/event) — despacha un trabajo en `DatabaseQueue`, lo drena y ejecuta el payload con `laravel.EventDispatcher` y dos oyentes encadenados.
- [Encolar un correo](/docs/es/demo/queued-mail) — despacha un trabajo en `DatabaseQueue` y envía el correo tras el drenado en línea.
- [Encolar una notificación](/docs/es/demo/notification) — despacha un trabajo en `DatabaseQueue`, guarda la notificación en la tabla `notifications` para el usuario autenticado (o `0` para invitados) y la envía por la capa de correo.

Las versiones en inglés están en `/docs/demo/{mail,event,queued-mail,notification}` y comparten los mismos endpoints y la misma visualización de configuración.

## Cómo está conectada la demo

- Rutas: `/docs/es/demo/{kind}` y `/docs/demo/{kind}` (GET muestra la página, POST ejecuta la acción) apuntan a `ACTION_DEMO` en `app/Http/Actions.blood` y se registran solo cuando `docs_enabled` es verdadero.
- Controlador: `app/Http/Controllers/DemoController.blood` valida la entrada con `FormRequest`, construye los valores JSON `DemoEventJob`, `DemoMailJob` y `DemoNotificationJob` para `DatabaseQueue`, y registra cada acción con `laravel.Log` (la demo de notificación usa `laravel.notification_log_level` para que las líneas coincidan con el nivel enviado).
- Cola: `DatabaseQueue.open()` persiste los trabajos en `queue_jobs` con tres intentos y 1s de espera. La demo drena los trabajos pendientes en línea con `work_with(now, handler)` para que los propios manejadores usen `Log`, `Mail` y `sql.Db` y el resultado sea visible de inmediato; las aplicaciones en producción ejecutan `work_loop_with`/`daemon_with` bajo un supervisor.
- Configuración: `AppSettings` en `config/app.blood` expone ahora los valores `MAIL_*` leídos de `.env` para que las páginas de demo puedan mostrarlos sin exponer `MAIL_PASSWORD`.

> **Nota para producción:** `Mail.send` ignora los fallos SMTP por diseño. Los manejadores de la demo usan `Mail.try_send` para registrar errores de entrega y devolver `.Fail(...)` en el correo encolado cuando falla SMTP. Usa `Mail.try_send` también en tu propio código cuando necesites reaccionar a fallos SMTP.

Anterior: [Capítulo 10 — Servicios, caché, colas, correo, eventos y registro](10-services-cache-queue-mail-events-log.md).
