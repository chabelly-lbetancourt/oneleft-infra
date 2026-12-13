# Entornos desplegados (pre y pro) con Docker Compose

[`compose.prod.yaml`](compose.prod.yaml) define un entorno desplegado de OneLeft: una instancia de AWS Lightsail
(Linux, 2 vCPU, 8 GB) por entorno, con las imágenes publicadas en GHCR (infra#4). El despliegue desde GitHub Actions
es infra#5.

## Cómo queda

- **Caddy es la única entrada** (puertos 80 y 443) y obtiene solo el certificado de Let's Encrypt para
  `ONELEFT_DOMAIN`. Desde el mismo origen sirve:

  | Ruta | Destino |
  |---|---|
  | `/auth/*` | Keycloak (`KC_HTTP_RELATIVE_PATH=/auth`), en modo producción (`start`) detrás del proxy |
  | `/api/*`, `/share/*`, `/api-docs/*`, `/swagger-ui*`, `/v3/api-docs*` | gateway |
  | `/grafana*` | Grafana, con su propio inicio de sesión (perfil `observability`) |
  | el resto | la web (nginx), que lleva cualquier ruta de la app a `index.html` |

- **Ningún otro puerto sale de la instancia**: PostgreSQL, Redis, RabbitMQ, Keycloak y los servicios solo se ven
  dentro de la red de Compose.
- **Imágenes:** `ghcr.io/chabelly-lbetancourt/oneleft-*`, con la etiqueta `latest` en pro y `pre` en pre
  (`ONELEFT_IMAGE_TAG`). La web no lleva ningún host compilado (`environment.pre.ts` y `environment.pro.ts`), así que
  la misma imagen vale para cualquier dominio.
- **El gateway detrás de Caddy** (`SERVER_FORWARD_HEADERS_STRATEGY=native`) toma la IP del cliente de
  `X-Forwarded-For`, así que el límite de peticiones sin sesión sigue siendo por persona y no por el proxy.
- **Datos de demostración:** pro nunca los carga (los *seeders* solo corren con `seed` y sin `pro`); pre los activa con
  `SPRING_PROFILES_ACTIVE=seed`.

### Memoria en una instancia de 8 GB

Cada contenedor tiene su límite (`mem_limit`), y cada JVM su `-Xmx` por debajo de él: así, un servicio que crece no
deja sin memoria a los demás (en local, con 3,8 GB para Docker, ya pasó en las entradas 13 y 14 del diario).

| Contenedor | Límite | JVM |
|---|---|---|
| gateway, users, social | 512 MB | `-Xmx288m` |
| plans | 640 MB | `-Xmx384m` |
| notifications, chat, reputation | 448 MB | `-Xmx256m` |
| Keycloak | 768 MB | `-Xmx512m` |
| PostgreSQL | 1 GB | `shared_buffers=256MB` |
| RabbitMQ | 384 MB | |
| Redis | 128 MB | `maxmemory 96mb`, se descartan primero las claves más antiguas |
| ranker (Python, HU-012) | 256 MB | |
| Caddy, la web, la copia | 128, 64 y 256 MB | |
| **Total** | **6,4 GB** | quedan unos 1,6 GB para el sistema y Docker |
| Observabilidad (opcional) | 768 MB | Prometheus 192, Loki 192 y Grafana 384 |

## Variables y secretos

Todo lo que cambia entre entornos va en un `.env` de la instancia, a partir de
[`.env.prod.example`](.env.prod.example). Ese `.env` no se sube nunca al repositorio. Las contraseñas tienen que ser
largas y aleatorias (`openssl rand -base64 32`).

Las variables `STORAGE_*` del bucket de las fotos las reciben `users` (fotos de perfil, HU-020) y `plans` (álbum de
fotos de cada plan, HU-052, bajo el prefijo `memories/`): un solo bucket y una sola clave para los dos. Sin ellas,
`plans` arranca igual, pero el álbum responde `503 memory.unavailable`.

La clave de Firebase (avisos en Android, frontend#55) no va en el `.env`: es un fichero aparte en la instancia, como
se explica [más abajo](#avisos-en-android-con-la-app-cerrada-firebase-frontend55).

## El realm de Keycloak

El realm de desarrollo trae personas de prueba con contraseñas conocidas y las URL locales de la web, así que no se
importa tal cual. [`keycloak/render-prod-realm.py`](keycloak/render-prod-realm.py) genera a partir de él
[`keycloak/oneleft-realm.prod.json`](keycloak/oneleft-realm.prod.json):

- sin usuarios;
- el cliente `oneleft-web` solo acepta `https://${ONELEFT_DOMAIN}/*` y `oneleft://*` (la app Android). Keycloak
  rellena el marcador `${ONELEFT_DOMAIN}` al importarlo.

```bash
keycloak/render-prod-realm.py
```

El realm de producción conserva el cliente `oneleft-accounts` (HU-045): con él, el servicio `users` borra la cuenta de
una persona en Keycloak cuando ella lo pide. Entra por *client credentials* y su cuenta de servicio solo puede gestionar
usuarios. Su secreto es `ACCOUNTS_CLIENT_SECRET`, **obligatorio y sin valor por defecto**: sin él, ni Keycloak importa el
realm ni Compose arranca `users`, en lugar de desplegar el de desarrollo.

La CI comprueba con `--check` que el realm de producción está al día. Si cambia el de desarrollo, hay que generarlo
de nuevo y subirlo en el mismo cambio. Como en local, el realm **solo se importa la primera vez**: en un entorno ya
desplegado, los cambios se aplican desde la consola (`https://<dominio>/auth/admin`). La persona administradora de la
app se crea también desde la consola.

## Crear un plan con una frase (HU-010)

`plans` pide a Claude (Anthropic, con Spring AI) que entienda la frase de quien crea un plan. Solo se activa si
`ANTHROPIC_API_KEY` tiene valor en el `.env` de la instancia: sin ella, el servicio arranca igual y el borrador
responde «no disponible». La frase sale de la instancia hacia el proveedor (no se guarda), y así lo dice el texto de
privacidad. El modelo se cambia con `PLAN_DRAFT_MODEL`.

## Avisos en Android con la app cerrada: Firebase (frontend#55)

`notifications` envía los avisos a la app Android por Firebase Cloud Messaging. Solo se activa si
`FCM_CREDENTIALS_FILE` tiene valor en el `.env` de la instancia: sin ella, el servicio arranca igual y los avisos solo
llegan con la app abierta (SSE y Web Push). La clave de la cuenta de servicio es un secreto y vive fuera del
repositorio, en una carpeta de la instancia que se monta en solo lectura (`FCM_CREDENTIALS_DIR`, por defecto
`~/.oneleft/fcm`, montada en `/run/secrets/fcm`).

1. En la [consola de Firebase](https://console.firebase.google.com/), proyecto `oneleft-c5549`: **Configuración del
   proyecto > Cuentas de servicio > Generar nueva clave privada**. Se descarga un JSON; no se pega en ningún chat ni
   se adjunta a issues.
2. En la instancia, la carpeta la crea el usuario de la instancia (no `sudo`) **antes del primer `up` que incluya
   este montaje**, tenga o no la clave (ver [Puesta en marcha](#puesta-en-marcha-en-la-instancia)):

```bash
mkdir -p ~/.oneleft/fcm
```

   Si ya hubo un `up` sin la carpeta, Docker la creó como `root` y el `scp` falla con `Permission denied`. Se
   recupera devolviéndola al usuario:

```bash
sudo chown "$USER": ~/.oneleft ~/.oneleft/fcm
```

   Después se copia el JSON por SSH (`scp`) como `~/.oneleft/fcm/service-account.json` y se borra la copia local.
3. El fichero queda con permisos `600` y como propietario el usuario con el que corre el contenedor (`oneleft`, sin
   privilegios), porque si no, no puede leerlo:

```bash
chmod 600 ~/.oneleft/fcm/service-account.json
```

```bash
sudo chown "$(docker run --rm --entrypoint id ghcr.io/chabelly-lbetancourt/oneleft-notifications:latest -u)" ~/.oneleft/fcm/service-account.json
```

4. En el `.env`: `FCM_CREDENTIALS_FILE=/run/secrets/fcm/service-account.json` (la ruta dentro del contenedor) y se
   recrea el servicio:

```bash
docker compose -f compose.prod.yaml up -d --wait notifications
```

El log dice `FCM is on for the Firebase project oneleft-c5549`. Con la variable puesta y el fichero ausente o ilegible,
`notifications` no arranca (`Cannot read the FCM service account in …`), para que un despliegue mal hecho se note.
`pre` y `pro` pueden usar la misma clave, porque la app Android es una sola. Si la clave se filtra: borrarla en la misma
pantalla de la consola, generar otra y repetir los pasos.

## Copia diaria de PostgreSQL

El servicio `backup` (imagen [`backup/`](backup), construida en la instancia) hace cada día, a `BACKUP_TIME` (UTC),
un `pg_dumpall` comprimido: todas las bases de datos y sus roles. Lo sube a
`s3://$BACKUP_BUCKET/postgres/oneleft-<fecha>.sql.gz`, en un bucket privado de Lightsail, y borra las copias con más
de `BACKUP_KEEP_DAYS` días.

```bash
# Una copia ahora mismo
docker compose -f compose.prod.yaml run --rm backup now
```

Para restaurar una copia en un PostgreSQL vacío (con el resto de servicios parados), el mismo contenedor tiene `aws` y
`psql`:

```bash
docker compose -f compose.prod.yaml run --rm --entrypoint sh backup -c 'aws s3 cp "s3://$BACKUP_BUCKET/postgres/oneleft-<fecha>.sql.gz" - | gunzip | psql -d postgres'
```

## Puesta en marcha en la instancia

La carpeta de la clave de Firebase se crea primero como el usuario de la instancia, también al actualizar una
instancia que aún no la tiene: si no existe, el `up` la crea Docker como `root` y luego no se puede copiar la clave
([Firebase](#avisos-en-android-con-la-app-cerrada-firebase-frontend55), paso 2).

```bash
mkdir -p ~/.oneleft/fcm
```

```bash
docker login ghcr.io
```

```bash
docker compose -f compose.prod.yaml pull
```

```bash
docker compose -f compose.prod.yaml up -d --wait
```

Con la observabilidad:

```bash
docker compose -f compose.prod.yaml --profile observability up -d --wait
```

`docker login` necesita un token de GitHub que solo pueda leer paquetes. Antes del primer arranque:

- el registro DNS del dominio debe apuntar a la IP estática de la instancia y los puertos 80 y 443 deben estar
  abiertos, para que Let's Encrypt pueda validar el dominio;
- el bucket de las fotos debe permitir `PUT` desde `https://<dominio>` (CORS);
- el cliente de Google debe tener la URI de redirección `https://<dominio>/auth/realms/oneleft/broker/google/endpoint`.

## Producción en local

La misma definición se prueba en el equipo con [`compose.prod.local.yaml`](compose.prod.local.yaml), que solo añade:

- Caddy en `https://localhost`, con su propia autoridad local;
- un servidor S3 (Versity) en lugar de los dos buckets de Lightsail;
- las imágenes compiladas en el equipo.

El stack de desarrollo se para antes, porque no caben los dos a la vez.

```bash
cd ../../oneleft-backend && ./mvnw -B -q -DskipTests package && for s in gateway users plans notifications chat social reputation ranker; do docker build -q -t oneleft/$s:prod-local $s; done
```

```bash
cd ../../oneleft-frontend && docker build --build-arg CONFIGURATION=production --secret id=primeui,src=.env -t oneleft/web:prod-local .
```

```bash
docker compose --env-file .env.prod.local -f compose.prod.yaml -f compose.prod.local.yaml up -d --wait
```

`.env.prod.local` (no se sube) sigue `.env.prod.example` con:

- `ONELEFT_DOMAIN=localhost`, `HSTS_MAX_AGE=0`, `ONELEFT_IMAGES=oneleft/`, `ONELEFT_IMAGE_TAG=prod-local` y
  `SPRING_PROFILES_ACTIVE=seed`;
- los dos buckets apuntando a `http://storage:7070` (`STORAGE_PUBLIC_ENDPOINT=http://localhost:7070`).

Al terminar se borra todo, volúmenes incluidos:

```bash
docker compose --env-file .env.prod.local -f compose.prod.yaml -f compose.prod.local.yaml down -v
```
