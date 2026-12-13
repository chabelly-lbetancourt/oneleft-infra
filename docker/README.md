# Entorno de desarrollo con Docker Compose

Levanta en local todas las dependencias que necesitan los microservicios de OneLeft.

Los entornos desplegados (pre y pro) usan otro Compose, con Caddy y HTTPS: [PRODUCCION.md](PRODUCCION.md).

## Uso

```bash
cd docker
cp .env.example .env      # credenciales solo para desarrollo local
docker compose up -d
docker compose ps         # todos los servicios deben aparecer como (healthy)
```

Para pararlo: `docker compose down` (conserva los datos) o `docker compose down -v` (borra también los volúmenes).

Con observabilidad (Prometheus, Loki y Grafana):

```bash
docker compose --profile observability up -d
```

## Servicios

| Servicio | Imagen | Puerto | Uso en OneLeft |
|---|---|---|---|
| PostgreSQL + PostGIS | `imresamu/postgis:17-3.5` | 5432 | Una base de datos por microservicio; PostGIS en `plans` |
| Redis | `redis:8-alpine` | 6379 | Posiciones en tiempo real (GEO), bloqueos distribuidos y caché |
| RabbitMQ | `rabbitmq:4-management-alpine` | 5672 · 15672 (consola) | Eventos entre microservicios |
| Keycloak | `quay.io/keycloak/keycloak:26.5` | 8180 | Identidad: OAuth2 / OpenID Connect |
| Mailpit | `axllent/mailpit:v1.27.0` | 1025 (SMTP) · 8025 (bandeja) | Captura los correos de Keycloak sin enviarlos (HU-067) |
| Almacenamiento de objetos | `versity/versitygw:v1.8.0` | 7070 | Fotos de perfil (HU-020) y álbumes de los planes (HU-052): compatible con S3, con enlaces firmados |

Todos los puertos del entorno de desarrollo (también los de los perfiles `backend`, `frontend` y `observability`) se
publican solo en `127.0.0.1`: se conecta con `localhost:<puerto>` desde el propio equipo, pero no desde otro de la
misma red. La app Android en el emulador llega con `adb reverse tcp:<puerto> tcp:<puerto>`, que también entra por
`127.0.0.1`. Así nadie de la misma red (por ejemplo, una wifi compartida) alcanza RabbitMQ, la base de datos ni las
consolas de administración.

Se usa `imresamu/postgis` porque la imagen oficial `postgis/postgis` solo se publica para `amd64`, y el
entorno de desarrollo es un Mac con Apple Silicon (`arm64`). Es la variante multiarquitectura que mantiene uno
de los responsables de la imagen oficial.

### Almacenamiento de las fotos (HU-020)

Las fotos de perfil van del navegador o la app al almacenamiento con enlaces firmados: `users` firma el enlace y
guarda dónde está cada foto, pero la foto nunca pasa por él. Las fotos del álbum de un plan (HU-052) siguen el mismo
camino con `plans`, en el mismo bucket y con las mismas variables `STORAGE_*`, bajo el prefijo `memories/`; sin
almacenamiento, `plans` arranca igual y el álbum responde `503 memory.unavailable`. En local, el almacenamiento es
[Versity S3 Gateway](https://github.com/versity/versitygw), un servidor compatible con S3 que ocupa unos 10 MB de
memoria. Se eligió porque MinIO dejó de publicar sus imágenes; el código es el mismo que con S3 (AWS SDK).

- **Claves:** `STORAGE_ACCESS_KEY` y `STORAGE_SECRET_KEY` de `.env` (las de `.env.example` sirven en local).
- **Bucket:** `oneleft-photos`, privado. Lo crea `users` o `plans` al arrancar si no existe; las fotos solo se ven
  con los enlaces firmados que da la API a quien ha iniciado sesión, y caducan en una hora.
- **Direcciones:** `users` y `plans` llaman al almacenamiento por la red interna (`http://storage:7070`), pero firman
  los enlaces para `http://localhost:7070`, que es donde llega el navegador. Para la app Android en el emulador:
  `adb reverse tcp:7070 tcp:7070`, como con el gateway y Keycloak.
- **CORS:** en local acepta cualquier origen, para la web en 4200 y 4300 y la app Android.
- **Al desplegar:** un bucket de S3 o de Lightsail en lugar de este contenedor. En `users` y `plans`,
  `STORAGE_ENDPOINT` y `STORAGE_PUBLIC_ENDPOINT` con la dirección del bucket, sus claves, `STORAGE_REGION`,
  `STORAGE_PATH_STYLE=false` y `STORAGE_CREATE_BUCKET=false`, y en el bucket una regla CORS que solo permita `PUT`
  desde el origen de la app.

## Microservicios en contenedores (perfil `backend`)

Con `oneleft-backend` clonado junto a `oneleft-infra` y sus JAR compilados:

```bash
(cd ../../oneleft-backend && ./mvnw -DskipTests package)
docker compose --profile backend --profile observability up -d --build
```

| Contenedor | Puerto | Notas |
|---|---|---|
| `oneleft-gateway` | 8080 | Swagger UI en <http://localhost:8080/swagger-ui.html> |
| `oneleft-users` | 8081 | Fotos de perfil en `oneleft-storage` (HU-020) |
| `oneleft-plans` | 8082 | Pregunta a `social` si se pueden ver los planes recientes de alguien (HU-048). Álbum de fotos de cada plan en `oneleft-storage` (HU-052) |
| `oneleft-notifications` | 8083 | Avisos de planes cercanos (HU-006); Web Push con las claves VAPID de `.env` y, en Android con la app cerrada, Firebase Cloud Messaging (frontend#55) |
| `oneleft-chat` | 8084 | Chat de cada plan (HU-008); el gateway hace de relé de su WebSocket en `ws://localhost:8080/ws/chat` |
| `oneleft-social` | 8085 | Seguir a personas (HU-047): perfiles públicos o privados y solicitudes; pregunta a `users` el nombre de alguien nuevo. Feed de actividad (HU-051): escucha los eventos de `plans` en las colas `social.*` de RabbitMQ y guarda en Redis la primera página de cada feed |
| `oneleft-reputation` | 8086 | Reputación dirigida por eventos (HU-009): escucha los eventos de `plans` en colas duraderas y guarda un libro de apuntes inmutable |

- **Tokens dentro de Docker:** Keycloak se configura con `KC_HOSTNAME=http://localhost:8180`, de modo que los
  tokens siempre llevan como emisor la URL pública, y con `KC_HOSTNAME_BACKCHANNEL_DYNAMIC` para que los
  contenedores descarguen sus claves por la red interna (`KEYCLOAK_JWKS=http://keycloak:8180/...`).
- **Realm ya creado:** el realm solo se importa en el primer arranque. Para aplicar cambios del cliente
  `oneleft-web` (por ejemplo, la URI de redirección de Swagger UI) a un Keycloak ya en marcha:
  `keycloak/sync-web-client.sh`.
- Los contenedores envían sus logs a Loki y Prometheus los alcanza en los mismos puertos publicados.
- **Datos de demostración (seed):** los servicios arrancan con los perfiles `observability,seed`: perfiles de
  `ana@oneleft.dev` y `admin@oneleft.dev` y 8 planes alrededor de Vallecas que empiezan en las próximas horas. Para
  arrancar sin datos, usa `SPRING_PROFILES_ACTIVE=observability docker compose --profile backend up -d`. Los usuarios
  de prueba tienen ids fijos en el realm para que el seed los enlace. En `notifications`, Lucía y Admin tienen los
  avisos activados alrededor de Vallecas: un plan que publique Ana allí les llega al momento.
- **Web Push (HU-006):** `notifications` firma los avisos con un par de claves VAPID. Se generan una vez con
  `./generate-vapid-keys.sh --write`, que las escribe en `.env` (nunca en el repositorio). Sin ellas, los avisos solo
  llegan dentro de la app. Cambiarlas invalida las suscripciones de los navegadores.
- **Firebase, avisos en Android con la app cerrada (frontend#55):** `notifications` envía los avisos a la app
  Android por Firebase Cloud Messaging con la clave de una cuenta de servicio del proyecto de Firebase
  (`oneleft-c5549`). Sin ella el servicio arranca igual y los avisos solo llegan con la app abierta. Para activarlo:
  1. En la [consola de Firebase](https://console.firebase.google.com/), proyecto `oneleft-c5549`: **Configuración del
     proyecto > Cuentas de servicio > Generar nueva clave privada**. Se descarga un JSON
     (`oneleft-c5549-firebase-adminsdk-….json`). Es un secreto: nunca en el repositorio, en un chat ni en una captura.
  2. Guárdalo fuera del repositorio, en la carpeta que se monta en el contenedor (`FCM_CREDENTIALS_DIR`, por defecto
     `~/.oneleft/fcm`), con el nombre `service-account.json` y solo legible por ti:
     `mkdir -p ~/.oneleft/fcm && mv ~/Downloads/oneleft-c5549-firebase-adminsdk-*.json ~/.oneleft/fcm/service-account.json && chmod 600 ~/.oneleft/fcm/service-account.json`
  3. En `.env`: `FCM_CREDENTIALS_FILE=/run/secrets/fcm/service-account.json` (la ruta dentro del contenedor; la
     carpeta se monta en solo lectura) y recrea el servicio: `docker compose --profile backend up -d notifications`.
     El log dice `FCM is on for the Firebase project oneleft-c5549`.

  Si la carpeta no existe, Docker la crea vacía al arrancar (por eso se monta la carpeta y no el fichero). Con
  `FCM_CREDENTIALS_FILE` puesta y el fichero ausente o ilegible, `notifications` **no arranca**
  (`Cannot read the FCM service account in …`): así un despliegue mal hecho se nota enseguida. Para apagarlo, deja
  `FCM_CREDENTIALS_FILE` vacía. Si se filtra la clave, bórrala en la misma pantalla de la consola y genera otra.
- **Correos de Keycloak (HU-067):** al registrarse con correo y contraseña hay que verificar el correo antes de
  entrar, y «¿Has olvidado tu contraseña?» envía un enlace para cambiarla. Quien entra con Google no verifica nada
  (`trustEmail`). En local, Keycloak envía por SMTP a Mailpit, que no los reenvía a nadie: se leen en
  <http://localhost:8025>. En producción se rellenan las variables `SMTP_*` de `.env` con un servidor real (por
  ejemplo, Amazon SES con `SMTP_AUTH=true` y `SMTP_STARTTLS=true`). Los correos salen en el idioma de la persona. Para
  aplicarlo a un Keycloak ya creado: `keycloak/sync-email.sh`.
- **Migraciones reescritas:** si Flyway no arranca porque una migración ya aplicada ha cambiado (por ejemplo, al
  renombrarlas al inglés en backend#33), vacía la base de datos del servicio y reinícialo:
  `postgres/reset-service-database.sh plans` (o `users`, `notifications`, `chat`, `social` o `reputation`). Solo en local: borra los datos de ese servicio.

## Modo volumen (50 personas y 500 planes)

Para probar la app con datos realistas (listas largas, mapas llenos, varios niveles de reputación) sin tocar el
entorno de desarrollo, el perfil `seed-volume` del backend (backend#167) siembra 50 personas sintéticas y 500 planes:
pasados, en curso y futuros. Los planes futuros empiezan entre el momento de la siembra y 48 h después.

- **Bases de datos aparte:** `users_volume`, `plans_volume`, `notifications_volume`, `chat_volume`, `social_volume` y
  `reputation_volume`, en el mismo PostgreSQL. También el vhost `volume` de RabbitMQ y el índice 1 de Redis. Las bases
  de datos de desarrollo, el vhost `/` y el índice 0 no se tocan nunca, y el seed pequeño (`seed`) no se ejecuta aquí,
  así que sus recuentos (los que usan los E2E) no cambian.
- **Guarda:** cada servicio solo siembra si su base de datos termina en `_volume`; si no, registra un ERROR y no hace
  nada. El perfil nunca se activa con `pro`, y los scripts de esta sección se niegan a borrar cualquier base de datos
  que no termine en `_volume`.
- **Datos sintéticos y deterministas:** los genera `oneleft-backend/tools/volume-seed` con una semilla fija; los ids
  son estables (los mismos en cada ejecución) y las fechas son relativas a cada ejecución.

### Primera vez

Con las dependencias en marcha (`docker compose up -d`) y las imágenes del backend construidas con el seeder:

```bash
volume/prepare-volume.sh
```

Crea las seis bases de datos (con PostGIS en `plans_volume`) y el vhost `volume`. Solo crea lo que falta: se puede
repetir. Después, las 50 cuentas en el Keycloak de desarrollo (`vol01@oneleft.test` a `vol50@oneleft.test`), con la
contraseña de prueba `VOLUME_USERS_PASSWORD` del `.env` (copiar la línea de `.env.example` si falta):

```bash
keycloak/sync-volume-users.sh
```

Lee `keycloak/oneleft-volume-users.json`, que escribe el generador del backend (no se edita a mano), y lo valida con
`keycloak/check-volume-users.py`. Las cuentas tienen ids fijos, el rol `user` y el correo verificado. Si ya existían,
recupera los nombres y el correo del fichero. La contraseña solo se lee del entorno: nunca se escribe en un fichero, en
la línea de órdenes de un proceso ni en la salida (el script solo imprime recuentos). Se puede repetir. Estas cuentas no
están en `oneleft-realm.json`, así que ni los E2E ni el realm de producción las ven.

### Cada ejecución

```bash
volume/run-volume.sh
```

Para los contenedores del backend, recrea el vhost `volume` (sin mensajes viejos con ids que se repiten), vacía el
índice 1 de Redis, toma el "ancla" (la hora de la VM de Docker, la misma que ven los servicios) y arranca el perfil
`backend` con `compose.volume.yaml`. Cada servicio borra lo que generó la ejecución anterior y lo genera de nuevo con
fechas relativas a esa ancla, en una sola transacción. Al terminar, el script comprueba que los seis servicios han
aplicado el ancla y, si alguno no, dice cuál y falla: basta con volver a ejecutarlo. Con `--build` reconstruye antes las
imágenes.

- **Refrescar las fechas:** volver a ejecutar `volume/run-volume.sh`. Un reinicio de un contenedor (o de Docker Desktop)
  conserva su ancla y no regenera nada.
- **Si un servicio tarda más de 15 minutos** desde el ancla en arrancar, no regenera (sus planes "futuros" ya habrían
  empezado) y el script falla al final. En este equipo de 8 GB puede pasar alguna vez: se repite.
- **Memoria:** es el mismo perfil `backend` de siempre, con las mismas imágenes; no añade contenedores.

### Qué se conserva y qué se regenera

- **Se regenera** todo lo que genera el seed: perfiles, preferencias y alertas de las 50 personas, los 500 planes y lo
  que cuelga de ellos (participantes, solicitudes, material, chat, actividad, avisos y reputación).
- **Se borra con los planes del volumen** lo que alguien haya hecho a mano dentro de ellos (por ejemplo, Ana apuntada a
  uno de esos planes), porque el plan cambia de fechas y de miembros.
- **Se conserva** lo hecho a mano fuera de esos planes, también por las 50 personas: un plan creado a mano, un
  seguimiento o una alerta que no están en el fichero, un bloqueo. La reputación derivada (rachas, insignias y
  puntuaciones) se recalcula con las reglas reales.
- Fuera de alcance: fotos y álbumes, bloqueos y denuncias, e historial de avisos enviados.

### Volver al modo desarrollo

```bash
docker compose --profile backend up -d
```

Compose ve otra configuración (sin el overlay) y recrea los servicios con las bases de datos de desarrollo y el perfil
`seed`. Las cuentas `volNN` solo deben usarse en modo volumen: si alguien entra con una de ellas en modo desarrollo,
`users` le crea un perfil en la base de datos de desarrollo y cambian los recuentos del seed pequeño.

### Retirarlo

```bash
volume/drop-volume.sh --with-users
```

Pide escribir `volume` para confirmar y se niega mientras algún contenedor del backend siga en modo volumen. Borra las
seis bases de datos `_volume` (lista fija, nada más), el vhost `volume` y el índice 1 de Redis. Con `--with-users` borra
también las 50 cuentas de Keycloak, solo por los ids del fichero (`keycloak/sync-volume-users.sh --delete`, que vuelve a
pedir confirmación); sin la opción, las cuentas se quedan.

## Web en contenedor (perfil `frontend`)

Con `oneleft-frontend` clonado junto a `oneleft-infra`, la web se construye con su propio `Dockerfile` y se sirve con
nginx en <http://localhost:4300>, junto al resto del stack:

```bash
docker compose --profile backend --profile frontend up -d --build
```

| Contenedor | Puerto | Notas |
|---|---|---|
| `oneleft-web` | 4300 | Imagen `oneleft/web:dev` compilada con la configuración `development` (API en `localhost:8080`, Keycloak en `localhost:8180`); salud en `/healthz` |

- **Licencia de PrimeUI:** se lee del `.env` de `oneleft-frontend` como secreto de BuildKit (`secrets.primeui`), así
  que nunca queda en la imagen ni en este repositorio. Sin ese fichero, la web se construye igual pero muestra el aviso
  de licencia de PrimeNG.
- **Origen permitido:** `http://localhost:4300` está en el cliente `oneleft-web` de Keycloak (redirección, orígenes y
  cierre de sesión) y en `CORS_ALLOWED_ORIGINS` del gateway. En un Keycloak ya creado: `keycloak/sync-web-client.sh`.
- `ng serve` (puerto 4200) sigue siendo lo más cómodo para desarrollar; el contenedor sirve para probar la imagen que se
  despliega.

## Observabilidad (perfil `observability`)

| Servicio | Imagen | Puerto | Uso |
|---|---|---|---|
| Prometheus | `prom/prometheus:v3.15.0` | 9090 | Métricas de los microservicios (`/actuator/prometheus`), Keycloak y RabbitMQ |
| Loki | `grafana/loki:3.7.8` | 3100 | Logs de los microservicios |
| Grafana | `grafana/grafana:13.2.2` | 3000 | Dashboards; acceso de lectura sin login en local |

- Los microservicios se ejecutan en el equipo (IntelliJ o `java -jar`), así que Prometheus los alcanza en
  `host.docker.internal:8080-8086` ([`observability/prometheus.yml`](observability/prometheus.yml)).
- Para enviar logs a Loki, los servicios se arrancan con el perfil `observability`
  (`SPRING_PROFILES_ACTIVE=observability`).
- Las fuentes de datos y el dashboard **OneLeft · Microservicios** se aprovisionan automáticamente desde
  [`observability/grafana`](observability/grafana): servicios activos, peticiones por segundo, latencia p95,
  porcentaje de errores 5xx, peticiones y latencia por servicio, respuestas por código HTTP, memoria de la JVM y logs.

Grafana: <http://localhost:3000> · Prometheus: <http://localhost:9090/targets>

## Bases de datos

El script [`postgres/init/01-databases.sql`](postgres/init/01-databases.sql) crea, en el primer arranque, una base
de datos por servicio (patrón *database per service*): `users`, `plans`, `chat`, `social`, `reputation`,
`notifications`, `ai` y `keycloak`, y activa PostGIS en `plans`.

El script solo se ejecuta con el volumen vacío. En un volumen anterior a un servicio nuevo, su base de datos se crea a
mano antes de arrancarlo; por ejemplo, para `social` (HU-047) o `reputation` (HU-009):

```bash
docker exec oneleft-postgres sh -c 'createdb -U "$POSTGRES_USER" social'
```

## Keycloak

Al arrancar se importa el realm [`keycloak/oneleft-realm.json`](keycloak/oneleft-realm.json):

| Elemento | Valor |
|---|---|
| Realm | `oneleft` (issuer `http://localhost:8180/realms/oneleft`) |
| Roles | `user` (por defecto) y `admin` |
| Cliente `oneleft-web` | Público, Authorization Code + PKCE (S256), para la app web (`localhost:4200` con `ng serve` y `localhost:4300` en contenedor) y Android (`https://localhost`, `oneleft://`) |
| Cliente `oneleft-api` | Confidencial, *client credentials*, para pruebas de integración |
| Usuarios de prueba | `ana@oneleft.dev` (user), `admin@oneleft.dev` (user, admin) y `lucia@oneleft.dev` (user, para los flujos de tres personas como la lista de espera), con las contraseñas definidas en el fichero del realm. En un Keycloak ya en marcha: `keycloak/sync-test-users.sh` |
| Proveedor `google` | «Continuar con Google» (HU-021). El *client id* y el secreto se leen de `GOOGLE_CLIENT_ID` y `GOOGLE_CLIENT_SECRET` del `.env` |
| Tema de login `oneleft` | `keycloak/themes/oneleft`: hereda de `keycloak.v2` con la identidad de la web (tipografías, colores, logo y textos es/en). En un Keycloak ya en marcha: `keycloak/sync-login-theme.sh` |

Consola de administración: <http://localhost:8180/admin> con las credenciales de `KEYCLOAK_ADMIN` del `.env`.

### Inicio de sesión con Google

1. En [Google Cloud Console](https://console.cloud.google.com), proyecto `OneLeft`: pantalla de consentimiento
   (audiencia externa, en modo prueba, con los correos de prueba) y un cliente OAuth de tipo *Aplicación web* con la
   URI de redirección `http://localhost:8180/realms/oneleft/broker/google/endpoint`.
2. Copiar el ID y el secreto del cliente en `GOOGLE_CLIENT_ID` y `GOOGLE_CLIENT_SECRET` del `.env`.
3. `docker compose up -d keycloak` y, si el realm ya estaba importado, `keycloak/sync-identity-providers.sh`
   (actualiza el proveedor sin perder las cuentas ya enlazadas).

La primera vez que alguien entra con Google se crea su cuenta con el rol `user`, y el perfil toma el nombre de Google.
Si ya existe una cuenta con el mismo correo, Keycloak pide confirmar con la contraseña de esa cuenta y las enlaza, en
lugar de crear otra.

> Todas las credenciales de este directorio son **solo para desarrollo local**. En AWS se usan secretos
> gestionados con AWS Secrets Manager.

## Comprobación rápida

```bash
# Token de prueba con el cliente oneleft-api
curl -s -X POST http://localhost:8180/realms/oneleft/protocol/openid-connect/token \
  -d grant_type=client_credentials -d client_id=oneleft-api -d client_secret=oneleft-api-dev-secret

# PostGIS
docker exec oneleft-postgres psql -U oneleft -d plans -c "select postgis_full_version();"
```
