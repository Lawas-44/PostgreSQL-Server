# Servidor PostgreSQL para ERP y Recursos Humanos

Documentación de la configuración del servidor de base de datos de la empresa: despliegue, red, almacenamiento, memoria, conexiones, trazabilidad y control de acceso.

| | |
|---|---|
| **SGBD** | PostgreSQL 16.4 (imagen oficial `postgres:16.4`) |
| **Plataforma** | Docker Compose |
| **Módulo** | ASGBD · Práctica 1 |
| **Responsable** | Luis Cornejo |

## Contenido

1. [Resumen de la configuración](#1-resumen-de-la-configuración)
2. [Arquitectura](#2-arquitectura)
3. [Estructura del repositorio](#3-estructura-del-repositorio)
4. [Despliegue](#4-despliegue)
5. [Configuración por requisito](#5-configuración-por-requisito)
   - [R1. Despliegue reproducible](#r1-despliegue-reproducible)
   - [R2. Acceso restringido a la red interna](#r2-acceso-restringido-a-la-red-interna)
   - [R3. Memoria](#r3-memoria)
   - [R4. Conexiones](#r4-conexiones)
   - [R5. Almacenamiento](#r5-almacenamiento)
   - [R6. Trazabilidad](#r6-trazabilidad)
   - [R7. Cuenta de la aplicación](#r7-cuenta-de-la-aplicación)
   - [R8. Acceso del personal](#r8-acceso-del-personal)
   - [R9. Recuperación ante caídas (ampliación)](#r9-recuperación-ante-caídas-ampliación)
6. [Operación](#6-operación)
7. [Verificación](#7-verificación)
8. [Alcance y limitaciones](#8-alcance-y-limitaciones)
9. [Control de versiones y entrega](#9-control-de-versiones-y-entrega)

---

## 1. Resumen de la configuración

| Requisito | Configuración aplicada | Sección |
|---|---|---|
| **R1** Despliegue reproducible | Imagen con versión fijada, secretos fuera del repositorio, volúmenes separados, límite de memoria y script de montaje idempotente. Validado en un clon limpio | [R1](#r1-despliegue-reproducible) |
| **R2** Acceso solo desde la red interna | Dos redes (`172.30.0.0/24` interna, `172.31.0.0/24` visitantes), sin puertos publicados. `pg_hba.conf` admite con `scram-sha-256` la red interna y rechaza visitantes y cualquier otro origen | [R2](#r2-acceso-restringido-a-la-red-interna) |
| **R3** Memoria | `shared_buffers = 512MB`, `work_mem = 6MB`, `maintenance_work_mem = 64MB`. Peor caso 1424 MB sobre 2048 MB (margen ≈ 30 %) | [R3](#r3-memoria) |
| **R4** Conexiones | `max_connections = 60` (50 de uso previsible + 3 reservadas + 7 de margen) | [R4](#r4-conexiones) |
| **R5** Almacenamiento | Tablespaces `erp` y `empleats`, cada uno en un volumen distinto, con tablas e índices asignados | [R5](#r5-almacenamiento) |
| **R6** Trazabilidad | Log en fichero persistente (`pgdata/log`) con conexiones aceptadas y rechazadas | [R6](#r6-trazabilidad) |
| **R7** Cuenta de la aplicación | `erp_app`: privilegios mínimos, `CONNECTION LIMIT 45`, contraseña sin caducidad. Propietarios de los datos sin acceso por login | [R7](#r7-cuenta-de-la-aplicación) |
| **R8** Acceso del personal | Una cuenta por persona, caducidad a 90 días, privilegios por rol de grupo y salario oculto a los analistas mediante privilegios por columna | [R8](#r8-acceso-del-personal) |
| **R9** Caídas *(ampliación, parcial)* | Reinicio automático del servidor (`restart: unless-stopped`) verificado con una caída simulada | [R9](#r9-recuperación-ante-caídas-ampliación) |

---

## 2. Arquitectura

```
                      ┌──────────────────────────────────────────┐
                      │            empresa-lcornejo-db           │
                      │          PostgreSQL 16.4 · 2 GB          │
                      │                                          │
 red interna          │   pg_hba.conf                            │
 172.30.0.0/24 ──────►│     172.30.0.0/24 → scram-sha-256        │
   client-interna     │     172.31.0.0/24 → reject               │
                      │     cualquier otro → reject              │
 red visitantes       │                                          │
 172.31.0.0/24 ──────►│   ./pgdata   (PGDATA, configuración, log)│
   client-visitants   │   erp_data   (tablespace erp)            │
                      │   empleats_data (tablespace empleats)    │
                      └──────────────────────────────────────────┘
```

### Componentes

| Contenedor | Función | Redes | Memoria |
|---|---|---|---|
| `empresa-lcornejo-db` | Servidor PostgreSQL | `interna`, `visitants` | 2 GB |
| `empresa-lcornejo-client-interna` | Cliente permanente que representa a los usuarios autorizados | `interna` | 64 MB |
| `empresa-lcornejo-client-visitants` | Cliente permanente que representa a los usuarios no autorizados | `visitants` | 64 MB |

Ningún contenedor publica puertos en el host. La administración se realiza con `docker exec` y las pruebas de acceso se ejecutan desde los clientes, que resuelven al servidor por su nombre mediante el DNS interno de Docker.

### Almacenamiento

| Almacén | Tipo | Ruta en el contenedor | Contenido |
|---|---|---|---|
| `./pgdata` | Bind mount | `/var/lib/postgresql/data` | Clúster (`PGDATA`), `postgresql.auto.conf`, `pg_hba.conf` y logs |
| `erp_data` | Volumen Docker | `/var/lib/postgresql/tablespaces/erp` | Tablespace `erp` |
| `empleats_data` | Volumen Docker | `/var/lib/postgresql/tablespaces/empleats` | Tablespace `empleats` |

### Modelo de datos

Base de datos `empresa`, con un esquema por área:

| Esquema | Propietario | Tablas | Tablespace |
|---|---|---|---|
| `erp` | `erp_owner` | `productes`, `comandes` | `erp` |
| `rrhh` | `rrhh_owner` | `empleats` | `empleats` |

---

## 3. Estructura del repositorio

```
CornejoLuis-ASGBD/
├── .gitignore
└── p1/
    ├── docker-compose.yml     Definición de servidor, clientes, redes y volúmenes
    ├── setup-env.sh           Montaje completo e idempotente del entorno
    ├── .env.example           Plantilla de variables (sin secretos)
    ├── conf/
    │   └── pg_hba.conf        Reglas de acceso
    ├── sql/
    │   ├── 01_tablespaces.sql
    │   ├── 02_logging.sql
    │   ├── 03_connexions.sql
    │   ├── 04_memoria.sql
    │   ├── 05_estructura.sql
    │   ├── 06_compte_erp.sql
    │   └── 07_personal.sql
    └── README.md
```

Los ficheros `p1/.env` (secretos) y `p1/pgdata/` (datos del servidor) no se versionan.

---

## 4. Despliegue

### Requisitos previos

- Docker Engine con el plugin Docker Compose v2
- Git
- Permisos de `sudo` (el directorio `pgdata` pertenece al usuario del servidor dentro del contenedor)

### Procedimiento

```bash
git clone <URL-del-repositorio>
cd CornejoLuis-ASGBD/p1

cp .env.example .env
nano .env                    # definir las tres contraseñas

sudo ./setup-env.sh
```

### Variables de entorno

| Variable | Uso |
|---|---|
| `POSTGRES_PASSWORD` | Superusuario `postgres` (se aplica solo en la primera inicialización de `pgdata`) |
| `ERP_PASSWORD` | Cuenta de conexión del ERP (`erp_app`) |
| `PERSONAL_PASSWORD` | Contraseña inicial de las cuentas del personal |

### Qué hace `setup-env.sh`

El script es **idempotente**: cada bloque comprueba si su cambio ya está aplicado, por lo que puede ejecutarse varias veces sin reiniciar el servidor ni duplicar objetos. Ejecuta, en orden:

1. Comprobación de que existe `.env`.
2. Arranque de servidor y clientes y espera a que el servidor esté `healthy`.
3. Asignación de propietario `postgres` a los directorios de los tablespaces.
4. Aplicación de `pg_hba.conf` y recarga.
5. Creación de tablespaces.
6. Registro en fichero, límite de conexiones y memoria (con reinicio cuando el parámetro es estático).
7. Estructura de datos y cuenta del ERP.
8. Cuentas del personal con caducidad calculada en el momento del despliegue.

---

## 5. Configuración por requisito

### R1. Despliegue reproducible

**Objetivo.** Que cualquier persona con el repositorio obtenga el mismo entorno, sin secretos expuestos.

#### `docker-compose.yml`

```yaml
services:
  db:
    container_name: empresa-lcornejo-db
    image: postgres:16.4
    restart: unless-stopped
    mem_limit: 2g
    environment:
      - POSTGRES_PASSWORD=${POSTGRES_PASSWORD}
    volumes:
      - ./pgdata:/var/lib/postgresql/data
      - erp_data:/var/lib/postgresql/tablespaces/erp
      - empleats_data:/var/lib/postgresql/tablespaces/empleats
    networks:
      - interna
      - visitants
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -h 127.0.0.1 -U postgres"]
      interval: 2s
      timeout: 5s
      retries: 30
      start_period: 10s

  client-interna:
    container_name: empresa-lcornejo-client-interna
    image: postgres:16.4
    restart: unless-stopped
    mem_limit: 64m
    command: ["sleep", "infinity"]
    environment:
      - PGHOST=empresa-lcornejo-db
      - PGDATABASE=empresa
    depends_on:
      db:
        condition: service_healthy
    networks:
      - interna

  client-visitants:
    container_name: empresa-lcornejo-client-visitants
    image: postgres:16.4
    restart: unless-stopped
    mem_limit: 64m
    command: ["sleep", "infinity"]
    environment:
      - PGHOST=empresa-lcornejo-db
      - PGDATABASE=empresa
    depends_on:
      db:
        condition: service_healthy
    networks:
      - visitants

networks:
  interna:
    ipam:
      config:
        - subnet: 172.30.0.0/24
  visitants:
    ipam:
      config:
        - subnet: 172.31.0.0/24

volumes:
  erp_data:
  empleats_data:
```

#### Decisiones

| Decisión | Motivo |
|---|---|
| `postgres:16.4` en lugar de `latest` o `16` | Versión exacta: el entorno es el mismo en cualquier máquina y fecha |
| Contraseñas en `.env` (ignorado por Git) con plantilla `.env.example` | Ningún secreto en el historial del repositorio |
| `PGDATA` en bind mount `./pgdata` | Los datos, la configuración y los logs sobreviven a la destrucción del contenedor y son visibles desde el host |
| Healthcheck por TCP (`-h 127.0.0.1`) | Durante la inicialización el servidor temporal solo escucha por socket Unix; el control por TCP espera al servidor definitivo |
| Sin `ports:` | El servidor no es accesible desde el host (R2) |
| `mem_limit` en servidor y clientes | Reproduce el límite de 2 GB y evita que los clientes consuman memoria del servidor |
| `depends_on: service_healthy` | Los clientes no arrancan hasta que el servidor acepta conexiones |

#### Verificación

Secretos fuera del repositorio:

```bash
git check-ignore -v p1/.env p1/pgdata
```
```
.gitignore:1:p1/.env     p1/.env
.gitignore:2:p1/pgdata/  p1/pgdata
```

Servidor sano, versión fijada y sin puertos publicados:

```bash
docker ps --filter name=empresa-lcornejo-db
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT version();"
```
```
CONTAINER ID   IMAGE           COMMAND                  CREATED       STATUS                 PORTS      NAMES
dd2fb4dd22e2   postgres:16.4   "docker-entrypoint.s…"   2 hours ago   Up 2 hours (healthy)   5432/tcp   empresa-lcornejo-db

 PostgreSQL 16.4 (Debian 16.4-1.pgdg120+2) on x86_64-pc-linux-gnu, compiled by gcc (Debian 12.2.0-14) 12.2.0, 64-bit
```

(`5432/tcp` es el puerto que declara la imagen dentro de las redes de Docker; no está publicado en el host.)

Reproducción en un clon limpio, con proyecto Compose distinto (`COMPOSE_PROJECT_NAME=p1prova`) para no compartir volúmenes ni redes con el entorno original:

```bash
git clone <repositorio> ~/prueba-p1 && cd ~/prueba-p1/p1
cp .env.example .env && nano .env
echo "COMPOSE_PROJECT_NAME=p1prova" >> .env
sudo ./setup-env.sh
```

El clon contiene solo los ficheros versionados y el script monta el escenario completo sin pasos manuales. Los parámetros, tablespaces, roles y reglas de acceso resultantes coinciden con los del entorno original. Al ser los contenedores de nombre fijo, el entorno original debe detenerse (`docker compose down`, sin `--volumes`) antes de levantar el clon.

Persistencia de datos tras destruir y recrear los contenedores:

```bash
docker compose down
docker compose up -d --wait
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "SELECT * FROM erp.productes;"
```
```
 id |        nom         |  preu  | stock
----+--------------------+--------+-------
  1 | Monitor            | 129.00 |    15
  2 | Cadira             |  89.50 |     8
  3 | MARCA-PERSISTENCIA |   1.00 |     1
(3 rows)
```

La fila de prueba insertada antes de `down` se conserva, porque los datos residen en `pgdata` y en los volúmenes, no en el contenedor. Una segunda ejecución de `setup-env.sh` termina sin errores y sin reiniciar el servidor.

---

### R2. Acceso restringido a la red interna

**Objetivo.** Solo los equipos de la red interna pueden conectarse. El rechazo de la red de visitantes lo decide el propio SGBD.

#### Red

El servidor está conectado a las dos redes y tiene una dirección en cada una. Las subredes son fijas para poder referenciarlas en las reglas de acceso.

```bash
docker network inspect p1_interna p1_visitants --format '{{.Name}}: {{(index .IPAM.Config 0).Subnet}}'
docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{$v.IPAddress}}{{"\n"}}{{end}}' empresa-lcornejo-db
```
```
p1_interna: 172.30.0.0/24
p1_visitants: 172.31.0.0/24

p1_interna 172.30.0.2
p1_visitants 172.31.0.2
```

#### `conf/pg_hba.conf`

```
# TYPE  DATABASE  USER  ADDRESS         METHOD

# Conexiones locales (dentro del contenedor, p. ej. docker exec)
local   all       all                   trust

# El propio servidor por TCP (healthcheck)
host    all       all   127.0.0.1/32    scram-sha-256

# Red de visitantes: rechazada siempre
host    all       all   172.31.0.0/24   reject

# Red interna: permitida con contraseña
host    all       all   172.30.0.0/24   scram-sha-256

# Cualquier otra procedencia: rechazada
host    all       all   0.0.0.0/0       reject
```

El fichero se copia al contenedor y se recarga la configuración (no requiere reinicio):

```bash
docker cp conf/pg_hba.conf empresa-lcornejo-db:/var/lib/postgresql/data/pg_hba.conf
docker exec -u root empresa-lcornejo-db chown postgres:postgres /var/lib/postgresql/data/pg_hba.conf
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT pg_reload_conf();"
```

#### Decisiones

| Decisión | Motivo |
|---|---|
| Orden de las reglas | PostgreSQL aplica la primera regla que coincide; el rechazo de visitantes precede a cualquier regla más amplia |
| `reject` para `172.31.0.0/24` | La conexión llega al servidor y este la rechaza explícitamente, con constancia en el log |
| `scram-sha-256` para la red interna | Método de autenticación recomendado, frente a `md5` o `trust` |
| `0.0.0.0/0 reject` al final | Cierra por defecto cualquier origen no previsto |
| `local … trust` | Solo accesible desde dentro del contenedor; permite administrar con `docker exec` |
| Regla `127.0.0.1/32` | Necesaria para el healthcheck |

#### Verificación

Reglas cargadas sin errores de sintaxis:

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT line_number, type, address, auth_method, error FROM pg_hba_file_rules;"
```
```
 line_number | type  |  address   |  auth_method  | error
-------------+-------+------------+---------------+-------
           4 | local |            | trust         |
           7 | host  | 127.0.0.1  | scram-sha-256 |
          10 | host  | 172.31.0.0 | reject        |
          13 | host  | 172.30.0.0 | scram-sha-256 |
          16 | host  | 0.0.0.0    | reject        |
(5 rows)
```

Conexión desde cada red:

```bash
set -a; source .env; set +a
docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U postgres -c "SELECT inet_client_addr(), current_user;"
docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" empresa-lcornejo-client-visitants \
  psql -h empresa-lcornejo-db -U postgres -c "SELECT inet_client_addr(), current_user;"
```
```
 inet_client_addr | current_user
------------------+--------------
 172.30.0.3       | postgres
(1 row)

psql: error: connection to server at "empresa-lcornejo-db" (172.31.0.2), port 5432 failed: FATAL:  pg_hba.conf rejects connection for host "172.31.0.3", user "postgres", database "empresa", no encryption
```

El cliente interno conecta. El de visitantes alcanza el servidor (la ruta existe) y es rechazado por la regla `reject`: la restricción la aplica el SGBD, no la red.

---

### R3. Memoria

**Objetivo.** Repartir los 2 GB de RAM de modo que la suma en el peor caso quepa en el límite del contenedor.

#### Dimensionado

| Concepto | Cálculo | MB |
|---|---|---|
| `shared_buffers` (≈ 25 % de la RAM) | fijo | 512 |
| `work_mem` en el peor caso | 60 conexiones × 6 MB × 2 operaciones | 720 |
| Autovacuum | 3 procesos × 64 MB (`maintenance_work_mem`) | 192 |
| **Total en el peor caso** | | **1424** |
| **Margen** (sistema operativo y procesos internos) | 2048 − 1424 | **624 (≈ 30 %)** |

`work_mem` se aplica por operación, no por conexión; por eso el cálculo supone dos operaciones simultáneas por conexión. El número de conexiones procede de [R4](#r4-conexiones).

#### `sql/04_memoria.sql`

```sql
ALTER SYSTEM SET shared_buffers = '512MB';
ALTER SYSTEM SET work_mem = '6MB';
ALTER SYSTEM SET maintenance_work_mem = '64MB';
```

`ALTER SYSTEM` escribe en `postgresql.auto.conf`, dentro de `PGDATA`, por lo que la configuración persiste con el volumen de datos.

| Parámetro | Contexto | Aplicación |
|---|---|---|
| `work_mem` | `user` | Recarga (`pg_reload_conf()`); se aplica a las sesiones nuevas |
| `shared_buffers` | `postmaster` | Reinicio del servidor |

#### Límite del contenedor

`mem_limit: 2g` en el servidor y `64m` en cada cliente (ver [R1](#r1-despliegue-reproducible)). Si el proceso supera el límite, Docker lo termina.

#### Verificación

```bash
docker inspect -f '{{.Name}}: {{.HostConfig.Memory}}' empresa-lcornejo-db empresa-lcornejo-client-interna empresa-lcornejo-client-visitants
docker stats --no-stream
docker exec empresa-lcornejo-db psql -U postgres -c "SHOW shared_buffers;" -c "SHOW work_mem;"
```
```
/empresa-lcornejo-db: 2147483648
/empresa-lcornejo-client-interna: 67108864
/empresa-lcornejo-client-visitants: 67108864

CONTAINER ID   NAME                                CPU %     MEM USAGE / LIMIT   MEM %
a15d22f3c93e   empresa-lcornejo-client-interna     0.00%     660KiB / 64MiB      1.01%
ae04c972f915   empresa-lcornejo-client-visitants   0.00%     552KiB / 64MiB      0.84%
dd2fb4dd22e2   empresa-lcornejo-db                 4.33%     63.55MiB / 2GiB     3.10%

 shared_buffers
----------------
 512MB

 work_mem
----------
 6MB
```

Comportamiento de cada parámetro tras `pg_reload_conf()`, sin reiniciar:

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT name, setting, pending_restart FROM pg_settings WHERE name IN ('work_mem', 'shared_buffers');"
```

`work_mem` pasa a 6 MB con `pending_restart = f`; `shared_buffers` conserva su valor anterior con `pending_restart = t` hasta el reinicio.

---

### R4. Conexiones

**Objetivo.** Admitir todas las conexiones previstas, sin permitir más de las necesarias.

#### Dimensionado

| Concepto | Conexiones |
|---|---|
| ERP: 3 instancias × 15 conexiones | 45 |
| Personal: 2 de RRHH + 3 analistas | 5 |
| **Uso máximo previsible** | **50** |
| `superuser_reserved_connections` (valor por defecto) | 3 |
| Margen para sesiones adicionales | 7 |
| **`max_connections`** | **60** |

- Las 3 conexiones reservadas garantizan que el administrador pueda entrar aunque la aplicación sature el servidor. Los usuarios normales disponen de 57.
- El margen de 7 cubre la rotación de analistas y sesiones múltiples por persona.
- No se mantiene el valor por defecto (100): cada conexión puede reservar memoria por operación, lo que penalizaría el reparto de [R3](#r3-memoria).

#### `sql/03_connexions.sql`

```sql
ALTER SYSTEM SET max_connections = 60;
```

`max_connections` tiene contexto `postmaster`: el valor se aplica tras reiniciar el servidor.

#### Verificación

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SHOW max_connections;"
```
```
 max_connections
-----------------
 60
(1 row)
```

Prueba de saturación: se abren 59 sesiones ocupadas, una sesión de conteo (la 60) y una conexión adicional desde esta (la 61):

```bash
docker exec empresa-lcornejo-db bash -c '
for i in $(seq 1 59); do
  psql -U postgres -c "SELECT pg_sleep(30)" > /dev/null 2>&1 &
done
sleep 8
psql -U postgres <<EOSQL
SELECT count(*) AS sesiones FROM pg_stat_activity WHERE backend_type = '"'"'client backend'"'"';
\! psql -U postgres -c "SELECT 1;" 2>&1
EOSQL
wait
'
```

La sesión 61 es rechazada con `FATAL: sorry, too many clients already`. Las sesiones se abren como superusuario por el socket local, por lo que pueden ocupar también las conexiones reservadas.

---

### R5. Almacenamiento

**Objetivo.** Separar físicamente los datos del ERP y los de los empleados.

#### `sql/01_tablespaces.sql`

```sql
CREATE TABLESPACE erp       LOCATION '/var/lib/postgresql/tablespaces/erp';
CREATE TABLESPACE empleats  LOCATION '/var/lib/postgresql/tablespaces/empleats';
```

Cada ubicación es el punto de montaje de un volumen Docker distinto. PostgreSQL exige que el directorio exista, esté vacío y pertenezca al usuario `postgres`; como un volumen nuevo se crea con propietario `root`, `setup-env.sh` ejecuta antes:

```bash
docker exec -u root empresa-lcornejo-db chown postgres:postgres \
  /var/lib/postgresql/tablespaces/erp /var/lib/postgresql/tablespaces/empleats
```

La creación está protegida por una comprobación previa, porque `CREATE TABLESPACE` falla si el tablespace ya existe.

Los objetos se asignan a cada tablespace con `TABLESPACE` en las tablas y `USING INDEX TABLESPACE` en las claves primarias (ver [R7](#r7-cuenta-de-la-aplicación)).

#### Verificación

Montajes del servidor y propietario de los directorios:

```bash
docker inspect -f '{{range .Mounts}}{{.Type}} {{.Name}} {{.Destination}}{{"\n"}}{{end}}' empresa-lcornejo-db
docker exec empresa-lcornejo-db ls -ld /var/lib/postgresql/tablespaces/erp /var/lib/postgresql/tablespaces/empleats
```
```
bind  /var/lib/postgresql/data
volume p1_empleats_data /var/lib/postgresql/tablespaces/empleats
volume p1_erp_data /var/lib/postgresql/tablespaces/erp
drwx------ 3 postgres postgres 4096 Nov  1 19:04 /var/lib/postgresql/tablespaces/empleats
drwx------ 3 postgres postgres 4096 Nov  1 19:04 /var/lib/postgresql/tablespaces/erp
```

Ubicación según el catálogo:

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT spcname, pg_tablespace_location(oid) AS ubicacion FROM pg_tablespace ORDER BY spcname;"
```
```
  spcname   |                ubicacion
------------+------------------------------------------
 empleats   | /var/lib/postgresql/tablespaces/empleats
 erp        | /var/lib/postgresql/tablespaces/erp
 pg_default |
 pg_global  |
(4 rows)
```

`pg_default` y `pg_global` residen en `PGDATA`, por eso no muestran ubicación.

Tablas e índices asignados a cada tablespace:

```bash
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "SELECT schemaname, tablename, tableowner, tablespace FROM pg_tables WHERE schemaname IN ('erp','rrhh') ORDER BY 1, 2;"
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "SELECT indexname, tablespace FROM pg_indexes WHERE schemaname IN ('erp','rrhh') ORDER BY indexname;"
```
```
 schemaname | tablename | tableowner | tablespace
------------+-----------+------------+------------
 erp        | comandes  | erp_owner  | erp
 erp        | productes | erp_owner  | erp
 rrhh       | empleats  | rrhh_owner | empleats
(3 rows)

   indexname    | tablespace
----------------+------------
 comandes_pkey  | erp
 empleats_pkey  | empleats
 productes_pkey | erp
(3 rows)
```

Los datos se conservan tras reiniciar el contenedor (`docker restart` y `docker compose up -d --wait`), al residir en volúmenes independientes.

---

### R6. Trazabilidad

**Objetivo.** Conservar un registro de la actividad del servidor, en particular de los intentos de conexión rechazados, que sobreviva a la destrucción del contenedor.

#### Funcionamiento

La imagen oficial escribe el log en la salida de errores del contenedor (`logging_collector = off`), por lo que se pierde con él. Con `logging_collector = on`, el servidor escribe ficheros en `log_directory`, cuyo valor por defecto (`log`) es relativo a `PGDATA`. Como `PGDATA` está montado en `./pgdata`, los ficheros quedan en `pgdata/log` del host sin necesidad de un volumen adicional.

#### `sql/02_logging.sql`

```sql
ALTER SYSTEM SET logging_collector = on;
ALTER SYSTEM SET log_connections = on;
```

| Parámetro | Contexto | Efecto |
|---|---|---|
| `logging_collector` | `postmaster` | Guarda los mensajes en fichero. Requiere reinicio |
| `log_connections` | `superuser-backend` | Registra las conexiones aceptadas. Se aplica con recarga |

Los intentos rechazados por `pg_hba.conf` se registran sin configuración adicional: son errores de nivel `FATAL`, incluidos en el nivel mínimo por defecto (`warning`).

#### Verificación

Fichero de log activo tras el reinicio:

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SHOW logging_collector;" -c "SELECT pg_current_logfile();"
```
```
 logging_collector
-------------------
 on

          pg_current_logfile
--------------------------------------
 log/postgresql-2026-11-01_190433.log
```

Conexiones rechazadas (desde el host; `sudo` es necesario porque el directorio pertenece al usuario del servidor y el comodín debe expandirlo un shell con permisos):

```bash
sudo bash -c "grep -h 'rejects' pgdata/log/postgresql-*.log | tail -n 3"
```
```
2026-11-01 20:03:19.676 UTC [14852] FATAL:  pg_hba.conf rejects connection for host "172.31.0.3", user "analista1", database "empresa", no encryption
2026-11-01 21:21:55.134 UTC [33532] FATAL:  pg_hba.conf rejects connection for host "172.31.0.3", user "postgres", database "empresa", no encryption
2026-11-01 21:21:55.673 UTC [33574] FATAL:  pg_hba.conf rejects connection for host "172.31.0.3", user "postgres", database "empresa", no encryption
```

Conexiones aceptadas:

```bash
sudo bash -c "grep -h 'connection authorized' pgdata/log/postgresql-*.log | tail -n 3"
```
```
2026-11-01 21:21:55.518 UTC [33566] LOG:  connection authorized: user=postgres database=postgres application_name=psql
2026-11-01 21:21:55.592 UTC [33573] LOG:  connection authorized: user=postgres database=postgres application_name=psql
2026-11-01 21:21:56.752 UTC [33583] LOG:  connection authorized: user=postgres database=empresa application_name=psql
```

Persistencia: tras `docker compose down` (que elimina contenedores y redes, pero no `pgdata` ni los volúmenes) el contenido de `pgdata/log` se mantiene y conserva los rechazos registrados.

---

### R7. Cuenta de la aplicación

**Objetivo.** Separar la propiedad de los datos de la cuenta con la que se conecta el ERP, y limitar esta última al mínimo imprescindible.

#### Diseño

| Rol | `LOGIN` | Función |
|---|---|---|
| `erp_owner` | No | Propietario del esquema `erp` y sus tablas |
| `rrhh_owner` | No | Propietario del esquema `rrhh` y sus tablas |
| `erp_app` | Sí | Cuenta de conexión del ERP. No posee ningún objeto |

Al no ser propietaria, `erp_app` no puede ejecutar `ALTER` ni `DROP` sobre las tablas: la estructura solo la modifica el administrador. Las tablas las crea `postgres` y después se transfiere su propiedad con `ALTER TABLE … OWNER TO`, de modo que los propietarios no necesitan privilegios sobre los tablespaces.

#### `sql/05_estructura.sql` (extracto)

```sql
-- Propietarios: sin LOGIN, nadie los usa para conectarse
CREATE ROLE erp_owner NOLOGIN;
CREATE ROLE rrhh_owner NOLOGIN;
CREATE DATABASE empresa;
\c empresa
CREATE SCHEMA erp AUTHORIZATION erp_owner;
CREATE SCHEMA rrhh AUTHORIZATION rrhh_owner;

-- Datos del ERP (tablespace erp)
CREATE TABLE erp.productes (
    id    SERIAL PRIMARY KEY USING INDEX TABLESPACE erp,
    nom   VARCHAR(100),
    preu  NUMERIC(10,2),
    stock INTEGER
) TABLESPACE erp;

CREATE TABLE erp.comandes (
    id            SERIAL PRIMARY KEY USING INDEX TABLESPACE erp,
    producte_id   INTEGER,
    quantitat     INTEGER,
    data_comanda  DATE DEFAULT current_date
) TABLESPACE erp;

-- Datos de los empleados (tablespace empleats)
CREATE TABLE rrhh.empleats (
    id           SERIAL PRIMARY KEY USING INDEX TABLESPACE empleats,
    nom          VARCHAR(100),
    cognoms      VARCHAR(100),
    departament  VARCHAR(50),
    salari       NUMERIC(10,2)
) TABLESPACE empleats;

-- Transferencia de propiedad
ALTER TABLE erp.productes OWNER TO erp_owner;
ALTER TABLE erp.comandes  OWNER TO erp_owner;
ALTER TABLE rrhh.empleats OWNER TO rrhh_owner;

-- (datos de ejemplo: productos, pedidos y empleados)
```

`USING INDEX TABLESPACE` coloca el índice de la clave primaria en el mismo tablespace que la tabla; sin esta cláusula iría a `pg_default`.

#### `sql/06_compte_erp.sql`

```sql
CREATE ROLE erp_app LOGIN PASSWORD :'erp_password' CONNECTION LIMIT 45 VALID UNTIL 'infinity';
\c empresa
GRANT CONNECT ON DATABASE empresa TO erp_app;
GRANT USAGE ON SCHEMA erp TO erp_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON erp.productes, erp.comandes TO erp_app;
GRANT USAGE ON SEQUENCE erp.productes_id_seq, erp.comandes_id_seq TO erp_app;
```

| Elemento | Motivo |
|---|---|
| `:'erp_password'` | Variable de `psql` suministrada con `-v` desde `.env`: la contraseña no aparece en ningún fichero versionado |
| `CONNECTION LIMIT 45` | 3 instancias × 15 conexiones. Es inferior a las 57 plazas disponibles para usuarios normales, por lo que el límite del rol actúa antes que el global |
| `VALID UNTIL 'infinity'` | La contraseña no caduca; se declara de forma explícita para que sea visible en `pg_roles` |
| Solo `SELECT/INSERT/UPDATE/DELETE` | Sin `CREATE` ni propiedad: no puede crear ni eliminar tablas |
| `USAGE` sobre las secuencias | Necesario para insertar en tablas con columnas `SERIAL` |
| Sin privilegios sobre `rrhh` | Los datos de empleados no pertenecen al ERP |

Aplicación:

```bash
set -a; source .env; set +a
docker exec -i empresa-lcornejo-db psql -U postgres < sql/05_estructura.sql
docker exec -i empresa-lcornejo-db psql -U postgres -v erp_password="$ERP_PASSWORD" < sql/06_compte_erp.sql
```

#### Verificación

Atributos de los roles:

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT rolname, rolcanlogin, rolconnlimit, rolvaliduntil FROM pg_roles WHERE rolname IN ('erp_owner','rrhh_owner','erp_app') ORDER BY rolname;"
```
```
  rolname   | rolcanlogin | rolconnlimit | rolvaliduntil
------------+-------------+--------------+---------------
 erp_app    | t           |           45 | infinity
 erp_owner  | f           |           -1 |
 rrhh_owner | f           |           -1 |
(3 rows)
```

Privilegios efectivos de `erp_app`, probados desde el cliente de la red interna:

```bash
docker exec -i -e PGPASSWORD="$ERP_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U erp_app -d empresa <<'EOF'
INSERT INTO erp.productes (nom, preu, stock) VALUES ('Teclat', 25.90, 10);
SELECT * FROM erp.productes;
UPDATE erp.productes SET stock = 9 WHERE nom = 'Teclat';
DELETE FROM erp.productes WHERE nom = 'Teclat';
CREATE TABLE erp.prova (id integer);
CREATE TABLE public.prova (id integer);
DROP TABLE erp.productes;
SELECT * FROM rrhh.empleats;
EOF
```

| Operación | Resultado |
|---|---|
| `INSERT`, `SELECT`, `UPDATE`, `DELETE` en `erp.productes` | Permitido |
| `CREATE TABLE` en `erp` y en `public` | Denegado |
| `DROP TABLE erp.productes` | Denegado (no es propietaria) |
| `SELECT` en `rrhh.empleats` | Denegado |

Límite de conexiones del rol: con 45 sesiones abiertas de `erp_app`, la siguiente es rechazada con `FATAL: too many connections for role "erp_app"`. Este mensaje es distinto del límite global (`too many clients already`, [R4](#r4-conexiones)) porque el límite del rol (45) se alcanza antes que el global.

---

### R8. Acceso del personal

**Objetivo.** Una cuenta por persona, contraseñas con caducidad máxima de 90 días, privilegios asignados por perfil y salario inaccesible para los analistas.

#### Diseño

| Rol | Tipo | Miembros | Privilegios |
|---|---|---|---|
| `rrhh_grup` | Grupo (`NOLOGIN`) | `rrhh1`, `rrhh2` | `SELECT/INSERT/UPDATE/DELETE` sobre `rrhh.empleats` (incluido el salario) |
| `analistes` | Grupo (`NOLOGIN`) | `analista1`, `analista2`, `analista3` | `SELECT` sobre las tablas del ERP y `SELECT` sobre las columnas `id`, `nom`, `cognoms` y `departament` de `rrhh.empleats` |

Los privilegios se conceden a los grupos y nunca a las personas: el alta o la baja de un analista se reduce a asignar o retirar un rol. Los privilegios por columna actúan como lista blanca: una columna añadida en el futuro a `rrhh.empleats` no es visible para los analistas hasta que se les conceda de forma expresa.

#### `sql/07_personal.sql`

```sql
-- Roles de grupo, uno por perfil de trabajo
CREATE ROLE rrhh_grup NOLOGIN;
CREATE ROLE analistes NOLOGIN;

-- Cuentas personales (contraseña y caducidad llegan como variables)
CREATE ROLE rrhh1     LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
CREATE ROLE rrhh2     LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
CREATE ROLE analista1 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
CREATE ROLE analista2 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
CREATE ROLE analista3 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';

-- Pertenencia a los grupos
GRANT rrhh_grup TO rrhh1, rrhh2;
GRANT analistes TO analista1, analista2, analista3;

\c empresa

-- RRHH: gestionan los datos de los empleados, salario incluido
GRANT CONNECT ON DATABASE empresa TO rrhh_grup;
GRANT USAGE ON SCHEMA rrhh TO rrhh_grup;
GRANT SELECT, INSERT, UPDATE, DELETE ON rrhh.empleats TO rrhh_grup;
GRANT USAGE ON SEQUENCE rrhh.empleats_id_seq TO rrhh_grup;

-- Analistas: datos del ERP y de los empleados, sin el salario
GRANT CONNECT ON DATABASE empresa TO analistes;
GRANT USAGE ON SCHEMA erp, rrhh TO analistes;
GRANT SELECT ON erp.productes, erp.comandes TO analistes;
GRANT SELECT (id, nom, cognoms, departament) ON rrhh.empleats TO analistes;
```

#### Contraseña y caducidad

- La contraseña inicial (`PERSONAL_PASSWORD`) se define en `.env` y llega al SQL como variable de `psql`. En un entorno productivo cada persona dispondría de la suya y la cambiaría en el primer acceso.
- La fecha de caducidad no se escribe en el SQL: la calcula el shell en el momento del despliegue (fecha actual + 90 días), de modo que el script crea cuentas válidas en cualquier fecha.
- PostgreSQL no obliga a rotar la contraseña: pasada la fecha de `VALID UNTIL`, el acceso falla hasta que el administrador la renueva (ver [Operación](#6-operación)).

```bash
set -a; source .env; set +a
CADUCA=$(date -d '+90 days' +%F)
docker exec -i empresa-lcornejo-db psql -U postgres \
  -v personal_password="$PERSONAL_PASSWORD" -v caduca="$CADUCA" < sql/07_personal.sql
```

#### Verificación

Cuentas y caducidad (columna `vigente`: la fecha está en el futuro y dentro de los 90 días):

```bash
docker exec empresa-lcornejo-db psql -U postgres -d postgres -c "SELECT rolname, rolcanlogin FROM pg_roles WHERE rolname IN ('rrhh1','rrhh2','analista1','analista2','analista3','rrhh_grup','analistes') ORDER BY rolname;"
docker exec empresa-lcornejo-db psql -U postgres -d postgres -c "SELECT rolname, rolvaliduntil, (rolvaliduntil > now() AND rolvaliduntil <= now() + interval '91 days') AS vigente FROM pg_roles WHERE rolname IN ('rrhh1','rrhh2','analista1','analista2','analista3') ORDER BY rolname;"
```
```
  rolname  | rolcanlogin
-----------+-------------
 analista1 | t
 analista2 | t
 analista3 | t
 analistes | f
 rrhh1     | t
 rrhh2     | t
 rrhh_grup | f
(7 rows)

  rolname  |     rolvaliduntil      | vigente
-----------+------------------------+---------
 analista1 | 2027-01-30 00:00:00+00 | t
 analista2 | 2027-01-30 00:00:00+00 | t
 analista3 | 2027-01-30 00:00:00+00 | t
 rrhh1     | 2027-01-30 00:00:00+00 | t
 rrhh2     | 2027-01-30 00:00:00+00 | t
(5 rows)
```

Pertenencia a los grupos y privilegios de la tabla de empleados:

```bash
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "\drg"
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "\dp rrhh.empleats"
```

`\drg` muestra las pertenencias a roles. `\dp` muestra los privilegios de `rrhh_grup` sobre la tabla completa y, en *Column privileges*, los de `analistes` limitados a las cuatro columnas permitidas.

Perfil analista (`analista1`):

```bash
docker exec -i -e PGPASSWORD="$PERSONAL_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U analista1 -d empresa <<'EOF'
SELECT id, nom, cognoms, departament FROM rrhh.empleats;
SELECT * FROM erp.productes;
SELECT salari FROM rrhh.empleats;
SELECT * FROM rrhh.empleats;
UPDATE erp.productes SET stock = 0;
EOF
```

| Consulta | Resultado |
|---|---|
| Columnas permitidas de `rrhh.empleats` | Permitido |
| `SELECT * FROM erp.productes` | Permitido |
| `SELECT salari …` | `permission denied for table empleats` |
| `SELECT * FROM rrhh.empleats` | `permission denied` (incluye `salari`) |
| `UPDATE erp.productes` | `permission denied` (solo lectura) |

Perfil RRHH (`rrhh1`): consulta y modifica los salarios (la prueba se ejecuta dentro de una transacción con `ROLLBACK` para no alterar los datos) y no tiene acceso al esquema `erp`.

```bash
docker exec -i -e PGPASSWORD="$PERSONAL_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U rrhh1 -d empresa <<'EOF'
SELECT nom, salari FROM rrhh.empleats;
BEGIN;
UPDATE rrhh.empleats SET salari = salari + 100 WHERE id = 1;
SELECT nom, salari FROM rrhh.empleats WHERE id = 1;
ROLLBACK;
SELECT * FROM erp.productes;
EOF
```

Resumen de privilegios efectivos, incluidos los heredados de los grupos:

```bash
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "SELECT has_column_privilege('analista1', 'rrhh.empleats', 'salari', 'SELECT') AS salari_analista1, has_column_privilege('rrhh1', 'rrhh.empleats', 'salari', 'SELECT') AS salari_rrhh1;"
```
```
 salari_analista1 | salari_rrhh1
------------------+--------------
 f                | t
(1 row)
```

Acceso desde la red de visitantes: las cuentas del personal se rechazan igualmente por `pg_hba.conf` (ver el rechazo de `analista1` en el log de [R6](#r6-trazabilidad)).

---

### R9. Recuperación ante caídas (ampliación)

**Alcance.** Ampliación opcional realizada solo en parte: reinicio automático del servidor tras una caída. No se ha verificado el comportamiento de las transacciones tras la caída (conservación de una confirmada, descarte de una sin confirmar) ni el efecto de relajar la durabilidad de las confirmaciones.

#### Política de reinicio

`restart: unless-stopped` en el servidor y en los clientes:

- Si el proceso termina de forma inesperada, Docker lo vuelve a arrancar.
- Si se reinicia Docker o la máquina, el contenedor se levanta de nuevo.
- Si el contenedor se detiene a propósito (`docker stop`), no se reinicia.

```bash
docker inspect -f '{{.Name}}: {{.HostConfig.RestartPolicy.Name}}' empresa-lcornejo-db empresa-lcornejo-client-interna empresa-lcornejo-client-visitants
```
```
/empresa-lcornejo-db: unless-stopped
/empresa-lcornejo-client-interna: unless-stopped
/empresa-lcornejo-client-visitants: unless-stopped
```

#### Verificación con una caída simulada

Se termina el proceso principal con `SIGKILL`, que no permite un cierre ordenado y equivale a una caída inesperada (`docker stop` no sirve para esta prueba: es una parada manual y no activa el reinicio).

```bash
sudo kill -9 $(sudo docker inspect -f '{{.State.Pid}}' empresa-lcornejo-db)
sleep 10
docker ps
docker inspect -f 'reinicios: {{.RestartCount}}' empresa-lcornejo-db
```
```
CONTAINER ID   IMAGE           COMMAND                  CREATED         STATUS                    PORTS      NAMES
b220f53076d0   postgres:16.4   "docker-entrypoint.s…"   2 minutes ago   Up 22 seconds (healthy)   5432/tcp   empresa-lcornejo-db

reinicios: 1
```

El contenedor se vuelve a levantar solo, está `healthy` y el contador de reinicios vale 1, sin intervención del administrador.

#### Recuperación registrada en el log

Gracias al log en fichero ([R6](#r6-trazabilidad)), la recuperación queda documentada:

```bash
sudo bash -c 'grep -h -E "properly shut down|redo|ready to accept" pgdata/log/postgresql-*.log | tail -n 6'
```
```
2026-10-28 11:48:29.457 UTC [1] LOG:  database system is ready to accept connections
2026-10-28 11:50:10.065 UTC [30] LOG:  database system was not properly shut down; automatic recovery in progress
2026-10-28 11:50:10.067 UTC [30] LOG:  redo starts at 0/19A4208
2026-10-28 11:50:10.067 UTC [30] LOG:  redo done at 0/19A4208 system usage: CPU: user: 0.00 s, system: 0.00 s, elapsed: 0.00 s
2026-10-28 11:50:10.079 UTC [28] LOG:  checkpoint complete: wrote 3 buffers (0.0%); …
2026-10-28 11:50:10.083 UTC [1] LOG:  database system is ready to accept connections
```

Secuencia: el servidor detecta que no se cerró correctamente, inicia la recuperación automática a partir del diario de transacciones (WAL), completa un punto de control y vuelve a aceptar conexiones. El punto de inicio y el de fin del `redo` coinciden porque no había actividad pendiente en el momento de la caída.

---

## 6. Operación

### Alta y baja de un analista

El alta consiste en crear la cuenta y asignarle el rol; la baja, en retirarlo. No se conceden privilegios directos.

```bash
# Alta
docker exec -i empresa-lcornejo-db psql -U postgres \
  -v personal_password="$PERSONAL_PASSWORD" -v caduca="$CADUCA" <<'EOF'
CREATE ROLE analista4 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
GRANT analistes TO analista4;
EOF

# Baja (pierde todo el acceso con una sola orden)
docker exec empresa-lcornejo-db psql -U postgres -c "REVOKE analistes FROM analista4;"

# Eliminación definitiva de la cuenta (no posee objetos)
docker exec empresa-lcornejo-db psql -U postgres -c "DROP ROLE analista4;"
```

Comprobación de privilegios:

```bash
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "SELECT has_table_privilege('analista4', 'erp.productes', 'SELECT');"
```

Devuelve `t` con el rol asignado y `f` tras la baja.

### Renovación de contraseñas caducadas

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "ALTER ROLE analista1 VALID UNTIL '2027-04-30';"
```

### Consulta del registro

```bash
sudo ls pgdata/log
sudo bash -c "grep -h 'rejects' pgdata/log/postgresql-*.log | tail"
```

### Cambio de parámetros

| Contexto del parámetro | Cómo se aplica |
|---|---|
| `user`, `superuser-backend`, `sighup` | `ALTER SYSTEM SET …;` seguido de `SELECT pg_reload_conf();` |
| `postmaster` (`max_connections`, `shared_buffers`, `logging_collector`) | `ALTER SYSTEM SET …;` y reinicio: `docker restart empresa-lcornejo-db && docker compose up -d --wait` |

La columna `pending_restart` de `pg_settings` indica los parámetros con un valor guardado que aún no está en uso.

### Ciclo de vida del entorno

| Acción | Comando | Efecto sobre los datos |
|---|---|---|
| Detener y eliminar contenedores y redes | `docker compose down` | Se conservan (`pgdata` y volúmenes) |
| Volver a levantar | `docker compose up -d --wait` | Recupera los datos existentes |
| Eliminar también los volúmenes | `docker compose down --volumes` | Borra `erp_data` y `empleats_data` (`pgdata` debe eliminarse a mano) |

`POSTGRES_PASSWORD` solo se aplica cuando `pgdata` está vacío. Para cambiar la contraseña de un clúster existente se usa `ALTER ROLE postgres PASSWORD '…'`.

---

## 7. Verificación

El repositorio incluye dos scripts de comprobación:

| Script | Uso |
|---|---|
| `check-env.sh` | Comprobación automática de la configuración completa. Muestra el resultado de cada control |
| `comprobar.sh` | Menú interactivo por bloque: permite ejecutar todas las comprobaciones de un bloque o una sola, mostrando la salida literal de `psql` y el veredicto |

```bash
bash comprobar.sh          # menú interactivo
bash comprobar.sh 5        # todas las comprobaciones del bloque 5
bash comprobar.sh todo     # todas, salvo las que alteran el servicio
```

Las pruebas que alteran el servicio (saturación de conexiones, relanzado de `setup-env.sh` y caída simulada) piden confirmación y no se incluyen en `todo`.

---

## 8. Alcance y limitaciones

- **Ampliación R9 parcial.** Solo se cubre el reinicio automático. Queda sin verificar el comportamiento transaccional tras la caída y el parámetro que relaja la durabilidad de las confirmaciones.
- **Cifrado de las conexiones.** Las conexiones dentro de la red interna no usan TLS (`no encryption` en el log). Se considera aceptable al ser una red privada de Docker sin puertos publicados; en un entorno productivo se recomienda habilitar SSL y exigirlo con `hostssl` en `pg_hba.conf`.
- **Contraseñas del personal.** La contraseña inicial es común a todas las cuentas y procede de `.env`; PostgreSQL no obliga a cambiarla en el primer acceso.
- **Rotación.** La caducidad la aplica el servidor, pero la renovación es una tarea manual del administrador.
- **Entorno de pruebas.** Los dos clientes sustituyen a los equipos reales de cada red; se mantienen en ejecución como parte del escenario.

---

## 9. Control de versiones y entrega

La versión entregada se identifica con la etiqueta `P1`:

```bash
git status
git tag P1
git push --tags
```

Documento publicado en:

```
https://github.com/fpmislata-asix2-asgbd/LuisCornejo-ASGBD/tree/P1/p1/README.md