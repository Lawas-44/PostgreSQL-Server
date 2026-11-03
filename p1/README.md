# Práctica 1: Instalación, configuración y control de acceso

**Módulo:** ASGBD · **SGBD elegido:** PostgreSQL 16.4 sobre Docker

## Tabla resumen

| Requisito | Cómo se ha resuelto | Evidencia |
| --- | --- | --- |
| 1. Despliegue reproducible | `docker-compose.yml` con imagen `postgres:16.4` (versión fijada), contraseñas en `.env` fuera del repositorio (con `.env.example`), volúmenes separados para el servidor (`pgdata`), el ERP (`erp_data`) y los empleados (`empleats_data`) y límite de memoria del contenedor (`mem_limit: 2g`). Incluye los dos clientes (uno por red) con los que se prueba el acceso. `setup-env.sh` monta todo el escenario. Probado en un clon limpio, y los datos continúan al destruir y recrear el servidor | [Paso 1](#paso-1-esqueleto-del-repositorio-y-primer-servidor), [Paso 2](#paso-2-volúmenes-separados-y-redes-de-docker), [Paso 7](#paso-7-reparto-de-memoria-y-límite-del-contenedor), [Paso 10](#paso-10-reproducción-del-escenario-desde-un-clon-limpio) |
| 2. Acceso restringido a la red interna | Servidor conectado a las dos redes (`172.30.0.0/24` y `172.31.0.0/24`), sin puertos publicados. `pg_hba.conf` permite con `scram-sha-256` solo la red interna y rechaza con `reject` la de visitantes y cualquier otro origen. Probado con un cliente permanente en cada red: el de la red interna conecta y el de visitantes es rechazado por el SGBD | [Paso 2](#paso-2-volúmenes-separados-y-redes-de-docker), [Paso 3](#paso-3-rechazo-de-la-red-de-visitantes-con-pg_hbaconf) |
| 3. Memoria | `shared_buffers = 512MB` (≈ 25 % de la RAM), `work_mem = 6MB` y `maintenance_work_mem = 64MB`. Peor caso: 512 + 60 × 6 × 2 + 3 × 64 = 1424 MB, con 624 MB (≈ 30 %) de margen. `work_mem` se cambia con recarga y `shared_buffers` requiere reinicio | [Paso 7](#paso-7-reparto-de-memoria-y-límite-del-contenedor) |
| 4. Conexiones | `max_connections = 60`: 45 conexiones del ERP (3 × 15) + 5 del personal = 50 de uso previsible, 3 reservadas a superusuarios y un margen de 7. Al superar el límite global, el servidor responde `too many clients already`. La cuenta del ERP tiene además `CONNECTION LIMIT 45` | [Paso 6](#paso-6-número-máximo-de-conexiones), [Paso 8](#paso-8-propietarios-esquemas-y-cuenta-de-conexión-del-erp) |
| 5. Almacenamiento | Tablespaces `erp` y `empleats`, cada uno en un volumen distinto, con las tablas y los índices reales asignados a cada uno. Ubicación consultada en `pg_tablespace` y datos conservados tras reiniciar el contenedor | [Paso 4](#paso-4-tablespaces-del-erp-y-de-los-empleados), [Paso 8](#paso-8-propietarios-esquemas-y-cuenta-de-conexión-del-erp) |
| 6. Trazabilidad | `logging_collector = on` (parámetro estático, aplicado con reinicio) y `log_connections = on`. El log se escribe en `log/`, relativo a `PGDATA`, que está montado en `./pgdata` del host. Los rechazos de `pg_hba.conf` aparecen en el fichero y este sobrevive a `docker compose down` | [Paso 5](#paso-5-registro-del-servidor-en-un-fichero-persistente) |
| 7. Cuenta de la aplicación | Propietarios `erp_owner` y `rrhh_owner` sin `LOGIN`, con los datos en sus tablespaces. El ERP se conecta con `erp_app`: solo `SELECT/INSERT/UPDATE/DELETE` en las tablas del ERP, `CONNECTION LIMIT 45` y `VALID UNTIL 'infinity'`. No puede crear ni eliminar tablas y, al superar su límite, el servidor lo rechaza | [Paso 8](#paso-8-propietarios-esquemas-y-cuenta-de-conexión-del-erp) |
| 8. Acceso del personal | Una cuenta por persona (`rrhh1`, `rrhh2`, `analista1-3`) con `VALID UNTIL` a 90 días. Los privilegios se asignan a los roles `rrhh_grup` y `analistes`. RRHH gestiona `rrhh.empleats` con el salario; los analistas leen el ERP y las columnas `id`, `nom`, `cognoms` y `departament` mediante privilegios por columna, y la consulta del salario es rechazada. Alta y baja de un analista con `GRANT`/`REVOKE` del rol | [Paso 9](#paso-9-cuentas-del-personal-roles-por-perfil-y-salario-oculto-a-los-analistas) |
| 9. Ampliación: caída súbita *(opcional)* | Realizada solo en parte. Política `restart: unless-stopped` en el servidor y en los clientes: tras matar el proceso del servidor con `kill -9`, el contenedor se vuelve a levantar solo (`RestartCount` = 1, `healthy`) y el log muestra la recuperación automática. No se ha demostrado la conservación de una transacción confirmada ni el descarte de una sin confirmar, ni la pérdida de una confirmada con la durabilidad relajada | [Paso 11](#paso-11-ampliación-reinicio-automático-tras-una-caída) |

---

## Paso 1: esqueleto del repositorio y primer servidor

### Objetivo

Dejar preparada la estructura del repositorio y levantar un primer servidor PostgreSQL con Docker Compose, con la versión fijada y sin secretos en el repositorio. Es la base del requisito 1 (despliegue reproducible).

### Estructura creada

```bash
mkdir -p CognomNom-ASGBD/p1/{conf,sql,img}
cd CognomNom-ASGBD
git init
```

La estructura sigue la que pide el enunciado: `p1/` contiene el `docker-compose.yml`, el `.env.example`, y las carpetas `conf/` (ficheros de configuración), `sql/` (scripts SQL) e `img/` (capturas).

### `.gitignore`

```
p1/.env
p1/pgdata/
```

**Por qué:** `p1/.env` contiene la contraseña real y no debe subirse al repositorio (requisito 1). `p1/pgdata/` son los ficheros binarios de datos del servidor (`PGDATA`), que no pertenecen al control de versiones.

### Variables de entorno

`p1/.env.example` (se sube al repositorio, sirve de plantilla):

```
POSTGRES_PASSWORD=cambia_esto
```

`p1/.env` (copia local con la contraseña real, ignorada por Git):

```bash
cp p1/.env.example p1/.env
```

### `p1/docker-compose.yml`

```yaml
services:
  db:
    container_name: empresa-lcornejo-db
    image: postgres:16.4
    environment:
      - POSTGRES_PASSWORD=${POSTGRES_PASSWORD}
    volumes:
      - ./pgdata:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -h 127.0.0.1 -U postgres"]
      interval: 2s
      timeout: 5s
      retries: 30
      start_period: 10s
```

### Decisiones tomadas y por qué

- **`image: postgres:16.4`**: el enunciado exige fijar la versión y prohíbe `latest`. El tag `16` apunta a la última versión menor y cambia con el tiempo; `16.4` es exacto, así que el despliegue es reproducible.
- **`POSTGRES_PASSWORD=${POSTGRES_PASSWORD}`**: Compose sustituye la variable leyendo el fichero `.env` de la misma carpeta, de modo que la contraseña no queda escrita en el YAML que se sube a Git.
- **`./pgdata:/var/lib/postgresql/data`**: el directorio de datos (`PGDATA`) vive en el host, fuera del contenedor. Si el contenedor se destruye, los datos se conservan.
- **`healthcheck` con `pg_isready -h 127.0.0.1`**: permite que `docker compose up -d --wait` espere hasta que el servidor esté listo. Se comprueba por TCP porque durante la inicialización el servidor temporal solo escucha por el socket Unix.
- **Sin sección `ports:`**: el requisito 2 prohíbe publicar puertos en el host, así que el acceso se hace con `docker exec` (y, más adelante, desde los dos contenedores cliente que se añaden a las redes de Docker).

### Arranque

```bash
cd p1
docker compose up -d --wait
```

### Comprobaciones

**1. El contenedor está en marcha, sano y sin puertos publicados:**

```bash
docker ps --filter name=empresa-lcornejo-db
```

Salida obtenida:

```
CONTAINER ID   IMAGE           COMMAND                  CREATED       STATUS                 PORTS      NAMES
dd2fb4dd22e2   postgres:16.4   "docker-entrypoint.s…"   2 hours ago   Up 2 hours (healthy)   5432/tcp   empresa-lcornejo-db
```

Debe verse `empresa-lcornejo-db` con estado `Up ... (healthy)` y la columna `PORTS` sin ningún puerto del host.

**2. El servidor responde y es la versión fijada:**

```bash
docker exec -it empresa-lcornejo-db psql -U postgres -c "SELECT version();"
```

Salida obtenida:

```
                                                       version
---------------------------------------------------------------------------------------------------------------------
 PostgreSQL 16.4 (Debian 16.4-1.pgdg120+2) on x86_64-pc-linux-gnu, compiled by gcc (Debian 12.2.0-14) 12.2.0, 64-bit
(1 row)
```

Debe empezar por `PostgreSQL 16.4`.

**3. Los secretos no están en el repositorio:**

```bash
git status
```

`p1/.env` y `p1/pgdata/` no deben aparecer; sí deben aparecer `.gitignore`, `p1/.env.example` y `p1/docker-compose.yml`.

### Estado

Base del requisito 1 conseguida. Queda por añadir: volúmenes separados para los tablespaces del ERP y de los empleados, las dos redes, el límite de memoria del contenedor y el script `setup-env.sh`.

---

## Paso 2: volúmenes separados y redes de Docker

### Objetivo

Preparar la infraestructura del escenario: dos redes (interna y visitantes), un volumen independiente para cada conjunto de datos (servidor, ERP y empleados) y un contenedor cliente permanente en cada red, que hace de usuario o aplicación que intenta conectarse. Es la base de los requisitos 1 (volúmenes separados), 2 (servidor conectado a las dos redes) y 5 (ubicaciones físicas de los tablespaces). En este paso todavía no se rechaza a nadie: eso se hace en el siguiente.

### Cambios en `p1/docker-compose.yml`

```yaml
services:
  db:
    container_name: empresa-lcornejo-db
    image: postgres:16.4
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

  # Cliente de la red interna: representa a los usuarios y aplicaciones autorizados
  client-interna:
    container_name: empresa-lcornejo-client-interna
    image: postgres:16.4
    command: ["sleep", "infinity"]
    environment:
      - PGHOST=empresa-lcornejo-db
      - PGDATABASE=empresa
    depends_on:
      db:
        condition: service_healthy
    networks:
      - interna

  # Cliente de la red de visitantes: representa a quien NO debe poder conectar
  client-visitants:
    container_name: empresa-lcornejo-client-visitants
    image: postgres:16.4
    command: ["sleep", "infinity"]
    environment:
      - PGHOST=empresa-lcornejo-db
      - PGDATABASE=empresa
    depends_on:
      db:
        condition: service_healthy
    networks:
      - visitants

volumes:
  erp_data:
  empleats_data:

networks:
  interna:
    ipam:
      config:
        - subnet: 172.30.0.0/24
  visitants:
    ipam:
      config:
        - subnet: 172.31.0.0/24
```

### Decisiones tomadas y por qué

- **Dos redes con subred fija** (`172.30.0.0/24` y `172.31.0.0/24`): son los rangos del enunciado. Fijarlos permite escribir más adelante reglas de acceso por rango de IP en `pg_hba.conf`.
- **Servidor conectado a las dos redes** (`networks: interna, visitants`): lo exige el requisito 2. El rechazo a los visitantes debe hacerlo el SGBD, no la ausencia de ruta, por eso el servidor tiene que ser alcanzable desde ambas.
- **Un cliente permanente por red** (`empresa-lcornejo-client-interna` en `interna` y `empresa-lcornejo-client-visitants` en `visitants`): representan a quien se conecta al servidor, uno desde la red autorizada y otro desde la que no lo está. Cada cliente está conectado **solo** a su red, de modo que la red desde la que llega la conexión viene dada por el contenedor desde el que se lanza, sin tener que crear contenedores temporales en cada prueba.
- **Misma imagen que el servidor** (`postgres:16.4`) para los clientes: ya incluye `psql` y no hace falta descargar nada más. El cliente no ejecuta ningún servidor, solo `sleep infinity` para mantenerse en marcha.
- **`PGHOST` y `PGDATABASE` en los clientes**: son las variables que usa `psql` por defecto, así que desde un cliente basta con indicar el usuario. La contraseña no se escribe aquí (el fichero se versiona): se pasa en cada prueba con `-e PGPASSWORD`.
- **`depends_on` con `service_healthy`**: los clientes arrancan cuando el servidor ya está sano.
- **Tres volúmenes separados**: `./pgdata` para el directorio de datos del servidor (`PGDATA`), `erp_data` para el tablespace del ERP y `empleats_data` para el de los empleados. Así se cumple "volums separats" del requisito 1 y los dos tablespaces del requisito 5 quedarán en volúmenes distintos.
- **Volúmenes con nombre para los tablespaces**: los gestiona Docker y no dependen de los permisos de una carpeta del host. Se conservan con `docker compose down` y solo se borrarían con `--volumes`.
- **Rutas bajo `/var/lib/postgresql/tablespaces/`**: cada tablespace es un directorio del sistema de ficheros, y debe existir y pertenecer al usuario del sistema operativo que ejecuta PostgreSQL.
- **Sin `ports:`**: se mantiene la decisión del paso 1 (requisito 2: no publicar puertos en el host).

### Aplicar los cambios

Se valida primero el fichero y después se recrea el entorno:

```bash
docker compose config
docker compose up -d --wait
```

`docker compose config` muestra el YAML ya interpretado, lo que permite comprobar que los volúmenes, las redes y las rutas son los esperados antes de arrancar. Al ejecutar `up`, Compose crea los dos clientes y detecta que la configuración ha cambiado y recrea el contenedor; los datos de `./pgdata` se conservan.

### Propiedad de los directorios de los tablespaces

Un volumen nuevo se crea con propietario `root`, y PostgreSQL necesita que el directorio de un tablespace pertenezca al usuario `postgres`:

```bash
docker exec -u root empresa-lcornejo-db chown postgres:postgres /var/lib/postgresql/tablespaces/erp /var/lib/postgresql/tablespaces/empleats
```

Este comando se incorporará a `setup-env.sh`, porque hace falta cada vez que se crean los volúmenes desde cero.

### Comprobaciones

**1. Las redes existen con las subredes correctas:**

```bash
docker network inspect p1_interna p1_visitants --format '{{.Name}}: {{(index .IPAM.Config 0).Subnet}}'
```

Salida obtenida:

```
p1_interna: 172.30.0.0/24
p1_visitants: 172.31.0.0/24
```

Deben aparecer `172.30.0.0/24` y `172.31.0.0/24`.

**2. El servidor está conectado a las dos redes, con una IP en cada una:**

```bash
docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{$v.IPAddress}}{{"\n"}}{{end}}' empresa-lcornejo-db
```

Salida obtenida:

```
p1_interna 172.30.0.2
p1_visitants 172.31.0.2
```

Debe verse una IP `172.30.0.x` en `p1_interna` y otra `172.31.0.x` en `p1_visitants`.

**3. Los tres volúmenes están montados y los de los tablespaces pertenecen a `postgres`:**

```bash
docker inspect -f '{{range .Mounts}}{{.Type}} {{.Name}} {{.Destination}}{{"\n"}}{{end}}' empresa-lcornejo-db
docker exec empresa-lcornejo-db ls -ld /var/lib/postgresql/tablespaces/erp /var/lib/postgresql/tablespaces/empleats
```

Salida obtenida:

```
bind  /var/lib/postgresql/data
volume p1_empleats_data /var/lib/postgresql/tablespaces/empleats
volume p1_erp_data /var/lib/postgresql/tablespaces/erp
drwx------ 3 postgres postgres 4096 Nov  1 19:04 /var/lib/postgresql/tablespaces/empleats
drwx------ 3 postgres postgres 4096 Nov  1 19:04 /var/lib/postgresql/tablespaces/erp
```

Deben verse tres montajes (`bind` en `/var/lib/postgresql/data` y `volume` en los otros dos) y el propietario `postgres postgres` en ambos directorios.

**4. El directorio de datos está realmente en el host:**

```bash
ls pgdata
```

Salida obtenida:

```
PG_VERSION
base
current_logfiles
global
log
pg_commit_ts
pg_dynshmem
pg_hba.conf
pg_ident.conf
pg_logical
pg_multixact
pg_notify
pg_replslot
pg_serial
pg_snapshots
pg_stat
pg_stat_tmp
pg_subtrans
pg_tblspc
pg_twophase
pg_wal
pg_xact
postgresql.auto.conf
postgresql.conf
postmaster.opts
postmaster.pid
```

Deben aparecer ficheros propios de PostgreSQL (`base`, `pg_wal`, `postgresql.conf`...).

**5. Cada cliente está en su red y solo en ella:**

```bash
docker inspect -f '{{.Name}}: {{.State.Status}} {{range $k,$v := .NetworkSettings.Networks}}{{$k}}={{$v.IPAddress}} {{end}}' empresa-lcornejo-client-interna empresa-lcornejo-client-visitants
```

Salida obtenida:

```
/empresa-lcornejo-client-interna: running p1_interna=172.30.0.3
/empresa-lcornejo-client-visitants: running p1_visitants=172.31.0.3
```

El cliente interno debe tener una IP `172.30.0.x` en `p1_interna` y el de visitantes una `172.31.0.x` en `p1_visitants`, sin más redes.

**6. El servidor y los clientes están en marcha, y ninguno publica puertos:**

```bash
docker ps
```

Salida obtenida:

```
CONTAINER ID   IMAGE           COMMAND                  CREATED       STATUS                 PORTS      NAMES
a15d22f3c93e   postgres:16.4   "docker-entrypoint.s…"   2 hours ago   Up 2 hours             5432/tcp   empresa-lcornejo-client-interna
ae04c972f915   postgres:16.4   "docker-entrypoint.s…"   2 hours ago   Up 2 hours             5432/tcp   empresa-lcornejo-client-visitants
dd2fb4dd22e2   postgres:16.4   "docker-entrypoint.s…"   2 hours ago   Up 2 hours (healthy)   5432/tcp   empresa-lcornejo-db
```

### Estado

Hecho: dos redes, servidor conectado a ambas, un cliente en cada red y tres volúmenes separados. Pendiente: crear los tablespaces en PostgreSQL (requisito 5), el rechazo de la red de visitantes (requisito 2), el límite de memoria del contenedor y el script `setup-env.sh`.

---

## Paso 3: rechazo de la red de visitantes con `pg_hba.conf`

### Objetivo

Hacer que sea el propio SGBD quien rechace las conexiones procedentes de la red de visitantes (`172.31.0.0/24`), de modo que solo puedan conectarse el ERP y el personal de la red interna (`172.30.0.0/24`). Cubre el requisito 2. El rechazo no puede deberse a la falta de ruta: el servidor está en las dos redes y debe ser él quien lea la regla y rechace.

### Estado inicial

Antes de modificar nada se consultó por dónde escucha el servidor y qué reglas de acceso tenía:

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SHOW listen_addresses;"
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT line_number, type, database, user_name, address, auth_method FROM pg_hba_file_rules;"
```

El parámetro `listen_addresses` indica en qué interfaces de red del servidor se aceptan conexiones, y `pg_hba.conf` (*host-based authentication*) decide quién puede conectarse, desde dónde y con qué método de autenticación. La vista `pg_hba_file_rules` muestra las reglas que el servidor tiene cargadas.

### Demostración previa: los dos clientes pueden conectar

Se usan los dos clientes permanentes del Paso 2 (`empresa-lcornejo-client-interna` en la red interna y `empresa-lcornejo-client-visitants` en la de visitantes) para lanzar `psql` contra el servidor. La contraseña se carga desde `.env` en la sesión del terminal, sin escribirla en ningún fichero versionado:

```bash
set -a; source .env; set +a
```

Desde el cliente de la red interna:

```bash
docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U postgres -c "SELECT inet_client_addr(), current_user;"
```

Desde el cliente de la red de visitantes:

```bash
docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" empresa-lcornejo-client-visitants \
  psql -h empresa-lcornejo-db -U postgres -c "SELECT inet_client_addr(), current_user;"
```

Salida obtenida (red interna):

```
 inet_client_addr | current_user
------------------+--------------
 172.30.0.3       | postgres
(1 row)
```

`docker exec` ejecuta `psql` dentro del cliente indicado, así que la conexión sale de la red de ese cliente; `-e PGPASSWORD` define la variable de entorno que usa `psql` para la contraseña y `inet_client_addr()` devuelve la IP desde la que el servidor ve al cliente. En esta situación ambos clientes entran, uno con una IP `172.30.0.x` y el otro con una `172.31.0.x`, lo que demuestra que el servidor aún no distingue entre redes.

### Fichero `p1/conf/pg_hba.conf`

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

### Decisiones tomadas y por qué

- **El orden de las reglas es relevante.** PostgreSQL aplica la primera regla que coincide, leyendo el fichero de arriba abajo. Por eso el rechazo de los visitantes va antes que cualquier regla más amplia.
- **`reject` para `172.31.0.0/24`.** Es el método de autenticación que rechaza la conexión. La decisión la toma el SGBD, tal y como exige el enunciado, no la ausencia de ruta.
- **`scram-sha-256` para `172.30.0.0/24`.** Es el método recomendado: pide contraseña y la verifica de forma segura, a diferencia de `md5` (antiguo) o `trust` (sin comprobación).
- **Regla final `0.0.0.0/0 reject`.** Cierra por defecto cualquier procedencia no prevista, en lugar de dejar el servidor abierto a lo que no se haya contemplado.
- **`local ... trust`.** Solo es alcanzable desde dentro del propio contenedor (socket Unix) y permite administrar con `docker exec ... psql` sin contraseña. Un cliente de cualquier red no puede usar este tipo de conexión, porque llega por TCP.
- **Regla `127.0.0.1/32`.** Permite las conexiones TCP del propio servidor, que son las que hace el `healthcheck` con `pg_isready -h 127.0.0.1`.

### Aplicación sin reiniciar

```bash
docker cp conf/pg_hba.conf empresa-lcornejo-db:/var/lib/postgresql/data/pg_hba.conf
docker exec -u root empresa-lcornejo-db chown postgres:postgres /var/lib/postgresql/data/pg_hba.conf
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT pg_reload_conf();"
```

`docker cp` copia el fichero al contenedor, el `chown` deja como propietario al usuario `postgres` y `pg_reload_conf()` recarga la configuración. Los cambios en `pg_hba.conf` no requieren reiniciar el servidor, solo recargar, y afectan únicamente a las conexiones nuevas.

### Comprobaciones

**1. El servidor ha cargado las reglas sin errores:**

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT line_number, type, address, auth_method, error FROM pg_hba_file_rules;"
```

Salida obtenida:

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

Deben aparecer las cinco reglas en el orden del fichero y la columna `error` vacía. Si el fichero contuviera errores, PostgreSQL mantendría la configuración anterior y la restricción no estaría activa.

**2. El cliente de la red interna conecta:**

```bash
docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U postgres -c "SELECT inet_client_addr(), current_user;"
```

Salida obtenida:

```
 inet_client_addr | current_user
------------------+--------------
 172.30.0.3       | postgres
(1 row)
```

**3. El cliente de la red de visitantes es rechazado por el servidor:**

```bash
docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" empresa-lcornejo-client-visitants \
  psql -h empresa-lcornejo-db -U postgres -c "SELECT inet_client_addr(), current_user;"
```

Salida obtenida:

```
psql: error: connection to server at "empresa-lcornejo-db" (172.31.0.2), port 5432 failed: FATAL:  pg_hba.conf rejects connection for host "172.31.0.3", user "postgres", database "empresa", no encryption
```

El mensaje de error indica que `pg_hba.conf` rechaza la conexión desde la IP del cliente. Como el cliente de visitantes está en la red `172.31.0.0/24` y el servidor también, esto demuestra que la ruta existe, que el servidor ha respondido y que el rechazo es una decisión del SGBD basada en la regla `reject`.

### Estado

Requisito 2 cubierto: el servidor está en las dos redes, no publica ningún puerto en el host y rechaza por configuración a la red de visitantes. Queda pendiente demostrar que los intentos rechazados quedan registrados en un fichero de log persistente (requisito 6).

---

## Paso 4: tablespaces del ERP y de los empleados

### Objetivo

Crear dos espacios de almacenamiento (*tablespaces*), uno para los datos del ERP y otro para los de los empleados, cada uno en un volumen distinto, y demostrar que se sabe dónde está físicamente cada uno y que los datos se mantienen al reiniciar el contenedor. Cubre el requisito 5.

### Qué es un tablespace en PostgreSQL

Un tablespace es simplemente un directorio del sistema de ficheros donde se guardan los ficheros de los objetos asignados a él. No hay que definir ficheros de datos ni tamaños inicial o máximo: crece según el espacio disponible en el volumen. Los tablespaces predefinidos `pg_default` y `pg_global` se encuentran dentro del directorio de datos (`PGDATA`).

Los directorios necesarios se prepararon en el Paso 2: `/var/lib/postgresql/tablespaces/erp` y `/var/lib/postgresql/tablespaces/empleats`, cada uno montado en un volumen propio y con propietario `postgres`. PostgreSQL exige que el directorio exista previamente y pertenezca al usuario del sistema operativo que ejecuta el servidor.

### Fichero `p1/sql/01_tablespaces.sql`

```sql
CREATE TABLESPACE erp LOCATION '/var/lib/postgresql/tablespaces/erp';
CREATE TABLESPACE empleats LOCATION '/var/lib/postgresql/tablespaces/empleats';
```

### Ejecución

```bash
docker exec -i empresa-lcornejo-db psql -U postgres < sql/01_tablespaces.sql
```

La opción `-i` mantiene la entrada estándar abierta y la redirección `<` entrega el fichero SQL a `psql`.

### Decisiones tomadas y por qué

- **Un tablespace por cada conjunto de datos.** El enunciado pide al menos dos, uno para el ERP (datos que crecen mucho) y otro para los empleados (datos pequeños y estables). Separarlos permite gestionar y ampliar el espacio de cada uno de forma independiente.
- **Cada tablespace en un volumen distinto.** Así los datos del ERP no comparten almacenamiento con los de los empleados ni con el directorio de datos del servidor, y el espacio del ERP puede crecer sin afectar a los demás.
- **Rutas dentro de `/var/lib/postgresql/tablespaces/`.** Se mantiene el patrón de ubicación fuera de `PGDATA` y los directorios quedan fácilmente identificables.

### Comprobaciones

**1. Ubicación física de cada tablespace (diccionario de datos):**

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT spcname, pg_tablespace_location(oid) AS ubicacion FROM pg_tablespace ORDER BY spcname;"
```

Salida obtenida:

```
  spcname   |                ubicacion
------------+------------------------------------------
 empleats   | /var/lib/postgresql/tablespaces/empleats
 erp        | /var/lib/postgresql/tablespaces/erp
 pg_default |
 pg_global  |
(4 rows)
```

`pg_default` y `pg_global` no muestran ubicación porque están dentro de `PGDATA`; `erp` y `empleats` muestran sus directorios. Esto demuestra dónde está físicamente cada espacio, consultando el catálogo del sistema.

**2. Tablas de prueba en cada tablespace:**

```bash
docker exec -i empresa-lcornejo-db psql -U postgres <<'EOF'
CREATE TABLE proves_erp (id integer, nota text) TABLESPACE erp;
CREATE TABLE proves_empleats (id integer, nota text) TABLESPACE empleats;
INSERT INTO proves_erp VALUES (1, 'dada de prova ERP');
INSERT INTO proves_empleats VALUES (1, 'dada de prova empleats');
EOF
```

Son tablas provisionales para demostrar el requisito; más adelante se sustituirán por las definitivas, propiedad de las cuentas propietarias.

**3. Cada tabla pertenece a su tablespace:**

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT relname, spcname FROM pg_class c LEFT JOIN pg_tablespace t ON c.reltablespace = t.oid WHERE relname IN ('proves_erp', 'proves_empleats');"
```

**4. Los ficheros están físicamente en cada volumen:**

```bash
docker exec empresa-lcornejo-db ls /var/lib/postgresql/tablespaces/erp /var/lib/postgresql/tablespaces/empleats
docker volume ls
```

Salida obtenida:

```
DRIVER    VOLUME NAME
local     31304fa238bb514def436064a096dd375a87f6d6b494573066ebdd4815defedf
local     722201a92eb6adb9dd6bac3e3283da8939e497378dc7a844e37c7a2c371261d3
local     p1_empleats_data
local     p1_erp_data
```

Dentro de cada directorio, PostgreSQL crea una carpeta propia de la versión del servidor. Su presencia demuestra que los datos de cada tablespace están en su volumen (`p1_erp_data` y `p1_empleats_data`) y no en el directorio de datos.

**5. Los datos se mantienen tras reiniciar el contenedor:**

```bash
docker restart empresa-lcornejo-db
docker compose up -d --wait
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT * FROM proves_erp;" -c "SELECT * FROM proves_empleats;"
```

`docker restart` detiene y vuelve a arrancar el contenedor, y `docker compose up -d --wait` espera a que esté de nuevo sano. Las filas insertadas siguen presentes en los dos tablespaces.

### Incorporación al script

Se añade al final de `setup-env.sh` la creación de los tablespaces, protegida con una comprobación para que el script se pueda ejecutar varias veces, ya que `CREATE TABLESPACE` falla si el tablespace ya existe:

```bash
### TABLESPACES
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SELECT 1 FROM pg_tablespace WHERE spcname='erp'")" != "1" ]; then
    docker exec -i empresa-lcornejo-db psql -U postgres < sql/01_tablespaces.sql
fi
```

La opción `-tAc` hace que `psql` devuelva solo el valor de la consulta, sin cabeceras ni formato, de modo que se pueda comparar en el `if`.

### Estado

Requisito 5 cubierto: dos tablespaces en volúmenes diferentes, ubicación física comprobada en el catálogo y datos persistentes tras reiniciar. Queda pendiente asignar los objetos reales a cada tablespace con las cuentas propietarias (requisito 7).

---

## Paso 5: registro del servidor en un fichero persistente

### Objetivo

Conseguir que los mensajes del servidor, y en particular los intentos de conexión rechazados del requisito 2, queden escritos en un fichero de una ubicación persistente, de modo que se conserven aunque el contenedor se destruya. Cubre el requisito 6.

### Cómo funciona el registro en la imagen de Docker

El registro del servidor (*server log*) es un fichero de texto donde PostgreSQL escribe su actividad: arranques y paradas, errores, avisos y, si se activa, las conexiones. No hay que confundirlo con el WAL, que es el diario binario de transacciones.

- El parámetro `logging_collector` decide dónde se escriben los mensajes. En la imagen oficial de Docker está **desactivado**: los mensajes van a la salida de errores y se consultan con `docker logs`, de modo que desaparecen con el contenedor.
- Con `logging_collector = on`, un proceso guarda los mensajes en ficheros dentro de `log_directory`, que por defecto vale `log` y es **relativo a `PGDATA`**.
- `PGDATA` (`/var/lib/postgresql/data`) está montado en `./pgdata` del host desde el Paso 1. Por tanto, los ficheros de log quedan en `pgdata/log`, fuera del contenedor, sin necesidad de añadir ningún volumen nuevo.
- `logging_collector` es un parámetro estático (contexto `postmaster`): requiere reiniciar el servidor.

### Estado inicial

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SHOW logging_collector;" -c "SHOW log_directory;" -c "SHOW data_directory;"
```

### Fichero `p1/sql/02_logging.sql`

```sql
ALTER SYSTEM SET logging_collector = on;
ALTER SYSTEM SET log_connections = on;
```

### Decisiones tomadas y por qué

- **`logging_collector = on`**: es lo que hace que los mensajes se guarden en ficheros en lugar de ir a la salida de errores del contenedor.
- **`log_directory` sin cambiar (`log`)**: al ser relativo a `PGDATA`, el log cae en `pgdata/log`, que ya es persistente. No hace falta modificarlo ni crear otro volumen.
- **`log_connections = on`**: registra cada inicio de sesión. Los intentos rechazados por `pg_hba.conf` ya se registran por defecto, porque son errores de nivel `fatal` (errores que cierran la sesión) y el nivel mínimo por defecto, `warning`, los incluye. Con este parámetro quedan además las conexiones aceptadas, lo que permite comparar unas con otras.
- **`ALTER SYSTEM`**: escribe los valores en `postgresql.auto.conf`, dentro de `PGDATA`, así que la configuración también persiste con el contenedor destruido.

### Aplicación

```bash
docker exec -i empresa-lcornejo-db psql -U postgres < sql/02_logging.sql
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT pg_reload_conf();"
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT name, setting, context, pending_restart FROM pg_settings WHERE name IN ('logging_collector', 'log_connections');"
```

Salida obtenida:

```
ALTER SYSTEM
ALTER SYSTEM

 pg_reload_conf
----------------
 t
(1 row)

       name        | setting |      context      | pending_restart
-------------------+---------+-------------------+-----------------
 log_connections   | on      | superuser-backend | f
 logging_collector | off     | postmaster        | t
(2 rows)
```

La recarga basta para `log_connections` (contexto `superuser-backend`: se aplica a las conexiones nuevas y lo fija un superusuario), que ya aparece como `on`. En cambio `logging_collector` es de contexto `postmaster`: el valor nuevo está escrito pero el servidor sigue usando `off` (`pending_restart = t`) hasta que se reinicie.

### Reinicio y valor en uso

```bash
docker restart empresa-lcornejo-db
docker compose up -d --wait
docker exec empresa-lcornejo-db psql -U postgres -c "SHOW logging_collector;" -c "SELECT pg_current_logfile();"
```

Salida obtenida:

```
 logging_collector
-------------------
 on
(1 row)

          pg_current_logfile
--------------------------------------
 log/postgresql-2026-11-01_190433.log
(1 row)
```

Tras reiniciar, `logging_collector` vale `on` y la función `pg_current_logfile()` indica el fichero donde se está escribiendo.

### Comprobaciones

**1. Un intento de conexión desde el cliente de la red de visitantes queda registrado:**

```bash
set -a; source .env; set +a
docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" empresa-lcornejo-client-visitants \
  psql -h empresa-lcornejo-db -U postgres -c "SELECT 1;"
```

Consulta del fichero de log desde el host (últimas tres líneas):

```bash
sudo bash -c "grep -h 'rejects' pgdata/log/postgresql-*.log | tail -n 3"
```

Salida obtenida:

```
2026-11-01 20:03:19.676 UTC [14852] FATAL:  pg_hba.conf rejects connection for host "172.31.0.3", user "analista1", database "empresa", no encryption
2026-11-01 21:21:55.134 UTC [33532] FATAL:  pg_hba.conf rejects connection for host "172.31.0.3", user "postgres", database "empresa", no encryption
2026-11-01 21:21:55.673 UTC [33574] FATAL:  pg_hba.conf rejects connection for host "172.31.0.3", user "postgres", database "empresa", no encryption
```

La línea `pg_hba.conf rejects connection` muestra la IP del cliente rechazado, el usuario y la base de datos, precedida de la fecha y el PID. Es el rastro del intento de conexión no permitido.

**2. Las conexiones aceptadas también se registran:**

```bash
docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U postgres -c "SELECT 1;" > /dev/null
sudo bash -c "grep -h 'connection authorized' pgdata/log/postgresql-*.log | tail -n 3"
```

Salida obtenida:

```
2026-11-01 21:21:55.518 UTC [33566] LOG:  connection authorized: user=postgres database=postgres application_name=psql
2026-11-01 21:21:55.592 UTC [33573] LOG:  connection authorized: user=postgres database=postgres application_name=psql
2026-11-01 21:21:56.752 UTC [33583] LOG:  connection authorized: user=postgres database=empresa application_name=psql
```

**3. El registro sobrevive a la destrucción del contenedor:**

```bash
docker compose down
sudo ls pgdata/log
sudo bash -c 'grep -h "rejects" pgdata/log/postgresql-*.log'
docker compose up -d --wait
```

Con el contenedor ya eliminado, el fichero de log sigue en `pgdata/log` del host y contiene el rechazo registrado. `sudo` es necesario porque el directorio pertenece al usuario con el que se ejecuta PostgreSQL dentro del contenedor. El comodín se pasa dentro de `bash -c` con comillas simples para que lo expanda el shell de root y no el del usuario, que no tiene permiso para listar el directorio.

`docker compose down` elimina el contenedor y las redes, pero no `./pgdata` ni los volúmenes con nombre, porque no se usa `--volumes`.

### Incorporación al script

```bash
### REGISTRE DEL SERVIDOR
# logging_collector es estatic: cal reiniciar perque s'aplique
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SHOW logging_collector")" != "on" ]; then
    docker exec -i empresa-lcornejo-db psql -U postgres < sql/02_logging.sql
    docker restart empresa-lcornejo-db
    docker compose up -d --wait
fi
```

El reinicio solo se ejecuta si el colector todavía no está activo, de forma que el script se puede lanzar varias veces sin reiniciar el servidor cada vez.

### Estado

Requisito 6 cubierto: los registros se escriben en un fichero dentro de `pgdata/log`, que es persistente, y los intentos de conexión rechazados de la red de visitantes aparecen en él.

---

## Paso 6: número máximo de conexiones

### Objetivo

Configurar el número máximo de conexiones simultáneas a partir de las del escenario: que el servidor admita todas las que el ERP y el personal pueden abrir a la vez, sin permitir más de las necesarias, y demostrar que al superar el límite el servidor rechaza la conexión y muestra el error correspondiente. Cubre el requisito 4.

### Parámetros implicados

- **`max_connections`**: número máximo de conexiones simultáneas que admite el servidor. Es un parámetro estático (contexto `postmaster`): el cambio requiere reiniciar el servidor.
- **`superuser_reserved_connections`**: número de conexiones que PostgreSQL aparta para los superusuarios (por defecto 3). Los usuarios normales solo pueden usar `max_connections` menos este valor, de manera que, aunque la aplicación llene todas sus conexiones, el administrador siempre puede entrar a resolver el problema.

### Cálculo

| Concepto | Conexiones |
| --- | --- |
| ERP: 3 instancias × 15 conexiones por instancia | 45 |
| Personal: 2 de RRHH + 3 analistas, 1 conexión cada uno | 5 |
| **Uso máximo previsible** | **50** |
| `superuser_reserved_connections` (valor por defecto) | 3 |
| Margen para sesiones adicionales | 7 |
| **`max_connections`** | **60** |

**Justificación del valor:**

- **50 conexiones de uso previsible**: salen directamente del escenario (3 × 15 del ERP más las 5 personas que se conectan directamente).
- **3 conexiones reservadas**: se mantiene el valor por defecto para que el administrador pueda conectarse siempre. Con `max_connections = 60`, los usuarios normales disponen de 57.
- **Margen de 7**: la plantilla de analistas cambia con frecuencia y una persona puede abrir más de una sesión, por lo que conviene no ajustar al límite exacto.
- **No se deja el valor por defecto (100)**: el requisito pide no admitir más conexiones de las necesarias y, además, cada conexión puede reservar memoria por sesión, de modo que un límite innecesariamente alto empeora el reparto de los 2 GB de RAM (se tendrá en cuenta en el cálculo de memoria del siguiente paso).

Es un valor defendible, no el único posible: lo relevante es que cada sumando está justificado por el escenario.

### Estado inicial

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT name, setting, context FROM pg_settings WHERE name IN ('max_connections', 'superuser_reserved_connections');"
```

### Fichero `p1/sql/03_connexions.sql`

```sql
ALTER SYSTEM SET max_connections = 60;
```

`ALTER SYSTEM` guarda el valor en `postgresql.auto.conf`, dentro de `PGDATA`, por lo que persiste aunque se destruya el contenedor.

### Aplicación

```bash
docker exec -i empresa-lcornejo-db psql -U postgres < sql/03_connexions.sql
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT pg_reload_conf();"
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT name, setting, pending_restart FROM pg_settings WHERE name = 'max_connections';"
```

Tras recargar la configuración, el valor en uso sigue siendo el anterior y `pending_restart` es `t`: al ser un parámetro de contexto `postmaster`, el valor nuevo no se aplica hasta reiniciar.

Reinicio y valor en uso:

```bash
docker restart empresa-lcornejo-db
docker compose up -d --wait
docker exec empresa-lcornejo-db psql -U postgres -c "SHOW max_connections;"
```

Salida obtenida:

```
 max_connections
-----------------
 60
(1 row)
```

### Comprobación: el servidor rechaza al superar el límite

Se abren 59 sesiones que permanecen ocupadas durante 30 segundos (`pg_sleep`) y se lanza una sesión más que cuenta las abiertas. Con esa sesión ya abierta se intenta una conexión adicional, que es la número 61 y no cabe:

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

Las sesiones se abren dentro del contenedor, por el socket local, como superusuario `postgres`, por lo que pueden ocupar también las conexiones reservadas. La consulta de conteo es la sesión número 60 y confirma que todas las ranuras están ocupadas. La conexión extra lanzada desde ella con `\!` (que ejecuta una orden de shell sin cerrar la sesión) es rechazada con el error `FATAL: sorry, too many clients already`, que es el mensaje del servidor cuando se supera `max_connections`.

Contar las sesiones también necesita una conexión: con las 60 ranuras ocupadas por sesiones dormidas, una consulta de conteo adicional ya no cabría. Por eso se usa una sesión de conteo como la número 60 y se prueba la 61 desde ella.

### Incorporación al script

```bash
### CONNEXIONS
# max_connections es estatic: cal reiniciar perque s'aplique
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SHOW max_connections")" != "60" ]; then
    docker exec -i empresa-lcornejo-db psql -U postgres < sql/03_connexions.sql
    docker restart empresa-lcornejo-db
    docker compose up -d --wait
fi
```

El reinicio solo se ejecuta si el valor en uso todavía no es el esperado, de forma que el script se puede lanzar varias veces sin reiniciar el servidor innecesariamente.

### Estado

Requisito 4 cubierto con `max_connections = 60`, calculado a partir del escenario, y demostrado el rechazo al superar el límite. Pendiente, para cuando existan cuentas normales, comprobar el límite propio de la cuenta del ERP (requisito 7).

---

## Paso 7: reparto de memoria y límite del contenedor

### Objetivo

Repartir los 2 GB de RAM del servidor entre la memoria compartida y la memoria por sesión u operación, con valores calculados de forma que la suma en el peor caso quepa en el límite del contenedor y deje margen para el sistema operativo. Además, demostrar que hay un parámetro de memoria que se cambia sin reiniciar y otro que requiere reiniciar. Cubre el requisito 3.

### Cómo usa la memoria PostgreSQL

| Tipo | Parámetro | Descripción |
| --- | --- | --- |
| Compartida (una vez para todo el servidor) | `shared_buffers` | Caché de datos que evita leer del disco. Parámetro estático (contexto `postmaster`) |
| Por sesión u operación (crece con las conexiones) | `work_mem` | Memoria para cada ordenación o combinación de tablas dentro de una consulta. Contexto `user` |
| Mantenimiento | `maintenance_work_mem` | Memoria de las tareas de mantenimiento, como el autovacuum |

`work_mem` se aplica **por operación, no por conexión**: una consulta con varias ordenaciones o combinaciones simultáneas puede usar varias veces ese valor. Por eso el cálculo del peor caso supone dos operaciones por conexión. El autovacuum lanza hasta `autovacuum_max_workers` procesos (3 por defecto) y cada uno puede usar `maintenance_work_mem`.

### Cálculo

El número de conexiones del requisito 4 influye directamente: son 60.

| Concepto | Cálculo | MB |
| --- | --- | --- |
| `shared_buffers` (≈ 25 % de 2048 MB) | fijo | 512 |
| `work_mem` en el peor caso | 60 conexiones × 6 MB × 2 operaciones | 720 |
| Autovacuum | 3 procesos × 64 MB (`maintenance_work_mem`) | 192 |
| **Total en el peor caso** | | **1424** |
| **Margen para el SO y los procesos internos** | 2048 − 1424 | **624 (≈ 30 %)** |

**Justificación de los valores:**

- **`shared_buffers = 512MB`**: se reserva aproximadamente el 25 % de la RAM, que es una proporción habitual para la caché compartida. Subirlo más restaría margen a la memoria que crece con las conexiones.
- **`work_mem = 6MB`**: con 60 conexiones y dos operaciones por conexión, cada MB de `work_mem` cuesta 120 MB en el peor caso. Con 6 MB la suma es 720 MB y se conserva casi un tercio de la memoria como margen.
- **`maintenance_work_mem = 64MB`**: se mantiene el valor por defecto, que con tres procesos de autovacuum suma 192 MB.
- **Margen del 30 %**: cubre el sistema operativo, la memoria propia de cada proceso del servidor y los procesos internos (escritor de WAL, *checkpointer*...), que no entran en el cálculo.
- **El peor caso es teórico**: exige que las 60 conexiones realicen a la vez dos operaciones que consuman todo su `work_mem`. Aun así se dimensiona para que la suma quepa, porque si el servidor intenta usar más memoria de la que tiene el contenedor, Docker lo mata.

### Límite de memoria del contenedor

En `p1/docker-compose.yml` se añade al servicio `db`:

```yaml
    image: postgres:16.4
    mem_limit: 2g
```

y, en los servicios `client-interna` y `client-visitants`:

```yaml
    mem_limit: 64m
```

`mem_limit` limita la RAM que el contenedor puede usar: si la supera, Docker lo mata. Así se reproduce en el despliegue el límite de 2 GB del enunciado (también cubre la parte "límites de recursos" del requisito 1). Los dos clientes, que solo ejecutan `psql` y `sleep`, llevan un límite propio de `mem_limit: 64m` para que no puedan consumir memoria que necesita el servidor.

```bash
docker compose up -d --wait
docker inspect -f '{{.Name}}: {{.HostConfig.Memory}}' empresa-lcornejo-db empresa-lcornejo-client-interna empresa-lcornejo-client-visitants
docker stats --no-stream
```

Salida obtenida:

```
/empresa-lcornejo-db: 2147483648
/empresa-lcornejo-client-interna: 67108864
/empresa-lcornejo-client-visitants: 67108864

CONTAINER ID   NAME                                CPU %     MEM USAGE / LIMIT   MEM %     NET I/O           BLOCK I/O         PIDS
a15d22f3c93e   empresa-lcornejo-client-interna     0.00%     660KiB / 64MiB      1.01%     60.1kB / 47.5kB   672kB / 0B        1
ae04c972f915   empresa-lcornejo-client-visitants   0.00%     552KiB / 64MiB      0.84%     7.33kB / 6.15kB   45.1kB / 0B       1
dd2fb4dd22e2   empresa-lcornejo-db                 4.33%     63.55MiB / 2GiB     3.10%     55.9kB / 64.4kB   78.2MB / 13.1MB   7
```

El valor `2147483648` corresponde a 2 GiB en bytes y `67108864` a 64 MiB (los clientes). `docker stats` muestra esos mismos límites en la columna `MEM USAGE / LIMIT`: el servidor usa unos 64 MiB de sus 2 GiB.

### Estado inicial

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT name, setting, unit, context FROM pg_settings WHERE name IN ('shared_buffers', 'work_mem', 'maintenance_work_mem', 'autovacuum_max_workers');"
```

### Fichero `p1/sql/04_memoria.sql`

```sql
ALTER SYSTEM SET shared_buffers = '512MB';
ALTER SYSTEM SET work_mem = '6MB';
ALTER SYSTEM SET maintenance_work_mem = '64MB';
```

### Parámetro que se cambia sin reiniciar y parámetro que requiere reinicio

```bash
docker exec -i empresa-lcornejo-db psql -U postgres < sql/04_memoria.sql
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT pg_reload_conf();"
docker exec empresa-lcornejo-db psql -U postgres -c "SHOW work_mem;" -c "SHOW shared_buffers;"
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT name, setting, pending_restart FROM pg_settings WHERE name IN ('work_mem', 'shared_buffers');"
```

- **`work_mem`** (contexto `user`) pasa de 4 MB a 6 MB solo con recargar la configuración, sin reiniciar: la nueva sesión ya muestra el valor nuevo y `pending_restart` es `f`.
- **`shared_buffers`** (contexto `postmaster`) mantiene el valor anterior (`128MB`) tras la recarga y `pending_restart` es `t`: el valor nuevo está guardado pero no está en uso hasta reiniciar.

Reinicio y valor en uso:

```bash
docker restart empresa-lcornejo-db
docker compose up -d --wait
docker exec empresa-lcornejo-db psql -U postgres -c "SHOW shared_buffers;" -c "SHOW work_mem;"
docker stats --no-stream
```

Salida obtenida:

```
 shared_buffers
----------------
 512MB
(1 row)

 work_mem
----------
 6MB
(1 row)

CONTAINER ID   NAME                                CPU %     MEM USAGE / LIMIT   MEM %     NET I/O           BLOCK I/O         PIDS
a15d22f3c93e   empresa-lcornejo-client-interna     0.00%     660KiB / 64MiB      1.01%     60.1kB / 47.5kB   672kB / 0B        1
ae04c972f915   empresa-lcornejo-client-visitants   0.00%     552KiB / 64MiB      0.84%     7.33kB / 6.15kB   45.1kB / 0B       1
dd2fb4dd22e2   empresa-lcornejo-db                 4.33%     63.55MiB / 2GiB     3.10%     55.9kB / 64.4kB   78.2MB / 13.1MB   7
```

Tras el reinicio `shared_buffers` vale `512MB`, lo que demuestra que el cambio solo se aplica al reiniciar, y el contenedor sigue sano con el límite de 2 GiB.

### Incorporación al script

```bash
### MEMORIA
# shared_buffers es estatic: cal reiniciar perque s'aplique
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SHOW shared_buffers")" != "512MB" ]; then
    docker exec -i empresa-lcornejo-db psql -U postgres < sql/04_memoria.sql
    docker restart empresa-lcornejo-db
    docker compose up -d --wait
fi
```

El `mem_limit: 2g` no necesita nada en el script: viaja en el propio `docker-compose.yml`.

### Estado

Requisito 3 cubierto: parámetros de memoria compartida y por operación calculados para que el peor caso (1424 MB) quepa en los 2 GB del contenedor con un margen del 30 %, y demostrados un parámetro que se cambia sin reiniciar (`work_mem`) y otro que requiere reinicio (`shared_buffers`).

---

## Paso 8: propietarios, esquemas y cuenta de conexión del ERP

### Objetivo

Crear las estructuras de datos reales (ERP y empleados) sobre los tablespaces del requisito 5, con cuentas propietarias que nadie utiliza para conectarse, y una cuenta distinta para que se conecte el ERP, que solo pueda consultar y modificar los datos del ERP, no pueda crear ni eliminar tablas, tenga un límite de conexiones y su contraseña no caduque. Cubre el requisito 7.

### Diseño

| Pieza | Descripción | Justificación |
| --- | --- | --- |
| `erp_owner` y `rrhh_owner` | Roles sin `LOGIN`, propietarios de los datos del ERP y de los empleados | Nadie puede iniciar sesión con ellos, de modo que la estructura de las tablas solo la puede modificar el administrador |
| `erp_app` | Rol con `LOGIN` que utiliza el ERP | No es propietario de ningún objeto: un error o un ataque en la aplicación no puede ejecutar `ALTER` ni `DROP` |
| `CONNECTION LIMIT 45` | 3 instancias × 15 conexiones | Es el nombre de conexiones que necesita el ERP (requisito 4), ni una más |
| `VALID UNTIL 'infinity'` | La contraseña no caduca | La aplicación no se queda sin acceso de forma inesperada |
| Esquemas `erp` y `rrhh` | Uno por cada propietario, dentro de la base de datos `empresa` | Separan los datos del ERP y de los empleados, pero permiten consultar ambos desde la misma base de datos |
| Privilegios de `erp_app` | `SELECT`, `INSERT`, `UPDATE` y `DELETE` sobre las tablas del ERP, y `USAGE` sobre sus secuencias | Es lo mínimo que necesita para trabajar con sus datos (principio de mínimo privilegio). Sin `CREATE` ni propiedad |

Las tablas las crea el administrador (`postgres`) y después se transfiere su propiedad a los propietarios con `ALTER TABLE ... OWNER TO`, de manera que los propietarios no necesitan privilegios sobre los tablespaces.

### Contraseña de la cuenta del ERP

La contraseña no se escribe en ningún fichero versionado: se define en `p1/.env` (y una plantilla sin valor real en `p1/.env.example`) y llega a los scripts SQL como una variable de `psql`.

```
ERP_PASSWORD=<contraseña de erp_app>
```

### Fichero `p1/sql/05_estructura.sql`

```sql
-- Eliminar las tablas provisionales del paso 4
DROP TABLE IF EXISTS proves_erp, proves_empleats;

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

-- Transferir la propiedad a los propietarios
ALTER TABLE erp.productes OWNER TO erp_owner;
ALTER TABLE erp.comandes OWNER TO erp_owner;
ALTER TABLE rrhh.empleats OWNER TO rrhh_owner;

-- Datos de ejemplo
INSERT INTO erp.productes (nom, preu, stock) VALUES ('Monitor', 129.00, 15), ('Cadira', 89.50, 8);
INSERT INTO erp.comandes (producte_id, quantitat) VALUES (1, 2), (2, 1);
INSERT INTO rrhh.empleats (nom, cognoms, departament, salari) VALUES
    ('Marta', 'Soler Pons', 'Comptabilitat', 28500.00),
    ('Pau', 'Ferrer Vidal', 'Vendes', 24000.00),
    ('Laia', 'Roca Mas', 'Logística', 22500.00);
```

Decisiones de este fichero:

- **Sin `LOGIN` en los propietarios**: un rol sin `LOGIN` existe, puede ser propietario de objetos y tener permisos, pero no se puede usar para conectarse.
- **`CREATE SCHEMA ... AUTHORIZATION`**: cada esquema pertenece desde su creación a su propietario.
- **`USING INDEX TABLESPACE` en las claves primarias**: sin esta cláusula, el índice de la clave primaria se guardaría en el tablespace por defecto (`pg_default`) y no en el volumen del tablespace de la tabla.
- **Datos de ejemplo**: se incluyen unas pocas filas para poder demostrar las consultas y los permisos. La tabla de empleados incluye la columna `salari`, necesaria para el requisito 8.

### Fichero `p1/sql/06_compte_erp.sql`

```sql
CREATE ROLE erp_app LOGIN PASSWORD :'erp_password' CONNECTION LIMIT 45 VALID UNTIL 'infinity';

\c empresa

GRANT CONNECT ON DATABASE empresa TO erp_app;
GRANT USAGE ON SCHEMA erp TO erp_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON erp.productes, erp.comandes TO erp_app;
GRANT USAGE ON SEQUENCE erp.productes_id_seq, erp.comandes_id_seq TO erp_app;
```

Decisiones de este fichero:

- **`:'erp_password'`**: variable de `psql` que se rellena con la opción `-v` al ejecutar el fichero, de modo que la contraseña procede de `.env` y no queda escrita en ningún fichero del repositorio.
- **`CONNECTION LIMIT 45`**: 3 instancias × 15 conexiones por instancia. Es menor que las 57 conexiones disponibles para usuarios normales (60 menos 3 reservadas), así que el límite del rol salta antes que el global.
- **`VALID UNTIL 'infinity'`**: la contraseña no caduca. Dejar el atributo sin indicar tendría el mismo efecto, pero así queda explícito y visible en `pg_roles`.
- **Solo `SELECT, INSERT, UPDATE, DELETE`**: sin `CREATE` ni propiedad de objetos, el rol no puede crear ni eliminar tablas.
- **`USAGE` sobre las secuencias**: para insertar en una tabla con una columna `SERIAL` se necesita este privilegio sobre la secuencia asociada.
- **Sin permisos sobre el esquema `rrhh`**: los datos de los empleados no pertenecen al ERP.

### Ejecución

```bash
set -a; source .env; set +a
docker exec -i empresa-lcornejo-db psql -U postgres < sql/05_estructura.sql
docker exec -i empresa-lcornejo-db psql -U postgres -v erp_password="$ERP_PASSWORD" < sql/06_compte_erp.sql
```

### Comprobaciones

**1. Roles y atributos:**

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT rolname, rolcanlogin, rolconnlimit, rolvaliduntil FROM pg_roles WHERE rolname IN ('erp_owner','rrhh_owner','erp_app') ORDER BY rolname;"
```

Salida obtenida:

```
  rolname   | rolcanlogin | rolconnlimit | rolvaliduntil
------------+-------------+--------------+---------------
 erp_app    | t           |           45 | infinity
 erp_owner  | f           |           -1 |
 rrhh_owner | f           |           -1 |
(3 rows)
```

Los propietarios no pueden iniciar sesión (`rolcanlogin = f`) y `erp_app` sí, con un límite de 45 conexiones y una contraseña que no caduca (`infinity`).

**2. Propietario y tablespace de las tablas y de los índices:**

```bash
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "SELECT schemaname, tablename, tableowner, tablespace FROM pg_tables WHERE schemaname IN ('erp','rrhh') ORDER BY 1, 2;"
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "SELECT indexname, tablespace FROM pg_indexes WHERE schemaname IN ('erp','rrhh') ORDER BY indexname;"
```

Salida obtenida:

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

Las tablas del ERP pertenecen a `erp_owner` y están en el tablespace `erp`; la de empleados pertenece a `rrhh_owner` y está en el tablespace `empleats`, y los índices están en los mismos tablespaces que sus tablas.

**3. El ERP puede trabajar con sus datos pero no cambiar la estructura:**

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

La cuenta de conexión del ERP puede insertar, consultar, modificar y eliminar filas de sus tablas, pero no puede crear tablas (ni en el esquema `erp` ni en `public`), no puede eliminar una tabla porque no es su propietario, y no tiene acceso a los datos de los empleados.

**4. Al superar su límite de conexiones, el servidor rechaza a la cuenta del ERP:**

```bash
docker exec empresa-lcornejo-db bash -c '
for i in $(seq 1 45); do
  psql -U erp_app -d empresa -c "SELECT pg_sleep(30)" > /dev/null 2>&1 &
done
sleep 8
psql -U postgres -c "SELECT usename, count(*) FROM pg_stat_activity WHERE usename = '"'"'erp_app'"'"' GROUP BY usename;"
psql -U erp_app -d empresa -c "SELECT 1;" 2>&1
wait
'
```

Se abren 45 sesiones con `erp_app`, el límite de su rol, y la siguiente es rechazada con `FATAL: too many connections for role "erp_app"`. Es un error distinto al del límite global (`too many clients already`, paso 6): salta antes porque el límite del rol (45) es menor que el número de conexiones disponibles para usuarios normales (57).

### Incorporación al script

```bash
### ESTRUCTURA I COMPTE DE L'ERP
# Les contrasenyes venen de .env, no dels fitxers SQL
set -a; source .env; set +a
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SELECT 1 FROM pg_database WHERE datname='empresa'")" != "1" ]; then
    docker exec -i empresa-lcornejo-db psql -U postgres < sql/05_estructura.sql
fi
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SELECT 1 FROM pg_roles WHERE rolname='erp_app'")" != "1" ]; then
    docker exec -i empresa-lcornejo-db psql -U postgres -v erp_password="$ERP_PASSWORD" < sql/06_compte_erp.sql
fi
```

Las comprobaciones evitan que el script falle al lanzarlo más de una vez, ya que `CREATE DATABASE` y `CREATE ROLE` no se pueden repetir.

### Estado

Requisito 7 cubierto: datos del ERP y de los empleados en cuentas propietarias sin acceso para conectarse y en sus tablespaces, y cuenta de conexión del ERP con permisos mínimos, límite de 45 conexiones y contraseña que no caduca. Pendiente: las cuentas del personal y los roles de grupo (requisito 8).

---

## Paso 9: cuentas del personal, roles por perfil y salario oculto a los analistas

### Objetivo

Dar a cada persona de RRHH y a cada analista una cuenta propia con una contraseña que caduca como máximo a los 90 días, asignar los privilegios a roles de grupo (uno por perfil de trabajo) y no directamente a las personas, y garantizar que los analistas pueden consultar los datos del ERP y de los empleados pero no los salarios. Cubre el requisito 8.

### Diseño

| Pieza | Descripción | Justificación |
| --- | --- | --- |
| `rrhh_grup` y `analistes` | Roles de grupo sin `LOGIN`, uno por perfil | Los privilegios se asignan a estos roles, nunca a las personas |
| `rrhh1`, `rrhh2` | Cuentas del personal de RRHH, miembros de `rrhh_grup` | Una cuenta por persona |
| `analista1`, `analista2`, `analista3` | Cuentas de los analistas, miembros de `analistes` | Una cuenta por persona. Dar de alta o de baja a un analista consiste solo en asignar o retirar el rol |
| `VALID UNTIL` | Caducidad de las contraseñas a 90 días | Lo exige el enunciado |

**Privilegios de cada grupo:**

- **`rrhh_grup`**: `SELECT`, `INSERT`, `UPDATE` y `DELETE` sobre `rrhh.empleats` (incluido el salario), `USAGE` sobre su secuencia y sobre el esquema `rrhh`.
- **`analistes`**: `SELECT` sobre las tablas del ERP y `SELECT` únicamente sobre las columnas `id`, `nom`, `cognoms` y `departament` de `rrhh.empleats`. No reciben ningún privilegio sobre la columna `salari`.

Al conceder `SELECT` columna a columna, una columna que se añada en el futuro a la tabla de empleados no será visible para los analistas mientras no se les conceda de forma explícita: el comportamiento por defecto es el más seguro.

### Contraseña inicial y fecha de caducidad

- **Contraseña inicial**: no se escribe en ningún fichero versionado. Se define en `p1/.env` (con una plantilla sin valor real en `p1/.env.example`) y llega al SQL como variable de `psql`. En un entorno real cada persona tendría la suya y la cambiaría en su primer acceso.

```
PERSONAL_PASSWORD=<contraseña inicial del personal>
```

- **Fecha de caducidad**: no se escribe a mano en el SQL. La calcula el shell en el momento de crear las cuentas (fecha actual + 90 días) y llega también como variable de `psql`. Así el script de despliegue sigue creando cuentas válidas al ejecutarlo en cualquier fecha futura.

`VALID UNTIL` fija la fecha a partir de la cual la contraseña deja de ser válida. PostgreSQL no obliga a rotarla por sí solo: cuando la fecha pasa, el administrador debe renovarla con `ALTER ROLE ... VALID UNTIL`. De esta forma una contraseña caduca como máximo cada 90 días y obliga a renovarla periódicamente.

### Fichero `p1/sql/07_personal.sql`

```sql
-- Roles de grupo, uno por perfil de trabajo
CREATE ROLE rrhh_grup NOLOGIN;
CREATE ROLE analistes NOLOGIN;

-- Cuentas personales (contraseña y caducidad llegan como variables)
CREATE ROLE rrhh1 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
CREATE ROLE rrhh2 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
CREATE ROLE analista1 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
CREATE ROLE analista2 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
CREATE ROLE analista3 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';

-- Pertenencia a los grupos
GRANT rrhh_grup TO rrhh1, rrhh2;
GRANT analistes TO analista1, analista2, analista3;

\c empresa

-- Personal de RRHH: gestionan los datos de los empleados, salario incluido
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

Decisiones de este fichero:

- **Roles de grupo sin `LOGIN`**: sirven solo para agrupar privilegios; nadie se conecta con ellos.
- **`GRANT <grupo> TO <personas>`**: hace a las personas miembros del grupo. Como `INHERIT` es el valor por defecto, heredan automáticamente todos los privilegios del grupo.
- **Privilegios por columna (`GRANT SELECT (columnas)`)**: es el mecanismo que permite que los analistas lean los datos de los empleados sin acceso al salario.
- **Los analistas no tienen permisos de escritura**: solo `SELECT`, ya que su trabajo es hacer informes.

### Ejecución

```bash
set -a; source .env; set +a
CADUCA=$(date -d '+90 days' +%F)
echo "Caducan el: $CADUCA"
docker exec -i empresa-lcornejo-db psql -U postgres -v personal_password="$PERSONAL_PASSWORD" -v caduca="$CADUCA" < sql/07_personal.sql
```

### Comprobaciones

**1. Cuentas, atributos y caducidad:**

```bash
docker exec empresa-lcornejo-db psql -U postgres -d postgres -c "SELECT rolname, rolcanlogin FROM pg_roles WHERE rolname IN ('rrhh1','rrhh2','analista1','analista2','analista3','rrhh_grup','analistes') ORDER BY rolname;"
docker exec empresa-lcornejo-db psql -U postgres -d postgres -c "SELECT rolname, rolvaliduntil, (rolvaliduntil > now() AND rolvaliduntil <= now() + interval '91 days') AS vigente FROM pg_roles WHERE rolname IN ('rrhh1','rrhh2','analista1','analista2','analista3') ORDER BY rolname;"
```

Salida obtenida:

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

Los grupos no pueden iniciar sesión (`rolcanlogin = f`) y no tienen caducidad. Las cinco cuentas personales sí pueden iniciar sesión y su contraseña caduca 90 días después de su creación.

**2. Los privilegios están en los grupos y no en las personas:**

```bash
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "\drg"
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "\dp rrhh.empleats"
```

`\drg` muestra a `rrhh1` y `rrhh2` como miembros de `rrhh_grup` y a los tres analistas como miembros de `analistes`. `\dp` muestra los privilegios sobre la tabla de empleados: los de `rrhh_grup` sobre toda la tabla y, en la columna *Column privileges*, los de `analistes` limitados a las cuatro columnas permitidas, sin `salari`.

**3. Un analista consulta los datos de los empleados, pero el salario es rechazado:**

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

Las dos primeras consultas funcionan. La consulta del salario es rechazada con `permission denied for table empleats`, y también `SELECT *`, porque incluye la columna prohibida. El `UPDATE` es rechazado porque los analistas solo tienen permiso de lectura.

**4. El personal de RRHH ve y modifica los salarios, pero no accede al ERP:**

```bash
docker exec -i -e PGPASSWORD="$PERSONAL_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U rrhh1 -d empresa <<'EOF'
SELECT nom, salari FROM rrhh.empleats;
BEGIN;
UPDATE rrhh.empleats SET salari = salari + 100 WHERE nom = 'Pau';
SELECT nom, salari FROM rrhh.empleats WHERE nom = 'Pau';
ROLLBACK;
SELECT * FROM erp.productes;
EOF
```

RRHH consulta el salario y puede modificarlo (el `UPDATE` se ejecuta dentro de una transacción que se deshace con `ROLLBACK` para no alterar los datos), pero no tiene acceso al esquema del ERP.

### Alta y baja de un analista: solo con el rol

**Alta.** Se crea una cuenta nueva y se le asigna únicamente el rol `analistes`, sin concederle ningún privilegio directamente:

```bash
docker exec -i empresa-lcornejo-db psql -U postgres -v personal_password="$PERSONAL_PASSWORD" -v caduca="$CADUCA" <<'EOF'
CREATE ROLE analista4 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
GRANT analistes TO analista4;
EOF
```

```bash
docker exec -i -e PGPASSWORD="$PERSONAL_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U analista4 -d empresa <<'EOF'
SELECT id, nom, cognoms, departament FROM rrhh.empleats;
SELECT * FROM erp.productes;
SELECT salari FROM rrhh.empleats;
EOF
```

El analista nuevo puede hacer las mismas consultas que el resto (datos del ERP y de los empleados) y recibe el mismo rechazo en el salario, solo por pertenecer al rol, sin ningún privilegio adicional.

**Baja.** Se le retira el rol:

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "REVOKE analistes FROM analista4;"
docker exec -i -e PGPASSWORD="$PERSONAL_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U analista4 -d empresa <<'EOF'
SELECT id, nom FROM rrhh.empleats;
SELECT * FROM erp.productes;
EOF
```

Con una sola orden, el analista pierde todos los privilegios: ya no puede acceder a ninguno de los dos esquemas.

**Comprobación con las funciones del catálogo:**

```bash
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "SELECT has_table_privilege('analista1', 'erp.productes', 'SELECT') AS analista1, has_table_privilege('analista4', 'erp.productes', 'SELECT') AS analista4;"
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "SELECT has_column_privilege('analista1', 'rrhh.empleats', 'salari', 'SELECT') AS salari_analista1, has_column_privilege('rrhh1', 'rrhh.empleats', 'salari', 'SELECT') AS salari_rrhh1;"
```

Salida obtenida:

```
 salari_analista1 | salari_rrhh1
------------------+--------------
 f                | t
(1 row)
```

`has_table_privilege` y `has_column_privilege` comprueban si un rol tiene un privilegio, tanto si lo tiene directamente como si lo hereda de un grupo. `analista1` puede leer el ERP y `analista4`, ya sin el rol, no; y el salario solo es visible para `rrhh1`.

Una vez hecha la demostración, se elimina la cuenta de prueba. Como no es propietaria de ningún objeto, no hace falta reasignar nada:

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "DROP ROLE analista4;"
```

### Incorporación al script

```bash
### COMPTES DEL PERSONAL
# La data de caducitat (90 dies) es calcula en el moment de crear els comptes
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SELECT 1 FROM pg_roles WHERE rolname='rrhh_grup'")" != "1" ]; then
    CADUCA=$(date -d '+90 days' +%F)
    docker exec -i empresa-lcornejo-db psql -U postgres \
        -v personal_password="$PERSONAL_PASSWORD" -v caduca="$CADUCA" < sql/07_personal.sql
fi
```

### Estado

Requisito 8 cubierto: una cuenta por persona con caducidad a 90 días, privilegios asignados a roles de grupo por perfil, salario oculto a los analistas mediante privilegios por columna, y alta y baja de un analista con un único `GRANT` o `REVOKE` del rol.

---

## Paso 10: reproducción del escenario desde un clon limpio

### Objetivo

Demostrar que el escenario se puede montar completo en otro lugar, solo con lo que hay en el repositorio, y que al destruir y volver a crear el servidor los datos continúan. Cierra el requisito 1 (despliegue reproducible).

### Preparación del repositorio

Antes de clonar se comprobó que `.env` y `pgdata/` quedan fuera de Git y que ninguna contraseña real está escrita en un fichero versionado:

```bash
git check-ignore -v p1/.env p1/pgdata
grep -rIl --exclude-dir=pgdata --exclude-dir=.git --exclude=.env -e "$POSTGRES_PASSWORD" -e "$ERP_PASSWORD" -e "$PERSONAL_PASSWORD" ..
```

Salida obtenida:

```
.gitignore:1:p1/.env     p1/.env
.gitignore:2:p1/pgdata/  p1/pgdata
```

El `grep` no devuelve ningún fichero: las contraseñas solo existen en el `.env` local. En el repositorio se incluye `p1/.env.example`, con los nombres de las variables y valores de relleno:

```
POSTGRES_PASSWORD=cambia_esto
ERP_PASSWORD=cambia_esto
PERSONAL_PASSWORD=cambia_esto
```

Se da permiso de ejecución al script (`chmod +x setup-env.sh`) y se confirma todo en un commit.

### Clon limpio en otra carpeta

```bash
git clone ~/Documentos/db/CornejoLuis-ASGBD ~/prueba-p1
cd ~/prueba-p1/p1
ls -la
```

Salida obtenida:

```
total 88
drwxr-xr-x. 1 Luis Luis   116 oct 27 09:31 .
drwxr-xr-x. 1 Luis Luis    32 oct 27 09:31 ..
drwxr-xr-x. 1 Luis Luis    22 oct 27 09:31 conf
-rw-r--r--. 1 Luis Luis  1620 oct 27 09:31 docker-compose.yml
-rw-r--r--. 1 Luis Luis   113 oct 27 09:31 .env.example
-rw-r--r--. 1 Luis Luis 76351 oct 27 09:31 README.md
-rwxr-xr-x. 1 Luis Luis  3155 oct 27 09:31 setup-env.sh
drwxr-xr-x. 1 Luis Luis   224 oct 27 09:31 sql
```

El clon contiene solo lo versionado: no hay `.env` ni `pgdata/`, y `setup-env.sh` conserva el permiso de ejecución.

### Decisiones tomadas y por qué

- **Se libera el entorno original sin borrar sus datos.** El contenedor y las redes tienen nombres y subredes fijos, así que no pueden existir a la vez dos entornos. Se ejecuta `docker compose down` **sin** `--volumes`, de modo que los volúmenes y `./pgdata` del original se conservan.
- **Se cambia el nombre del proyecto de Compose en el clon** (`COMPOSE_PROJECT_NAME=p1prova` en su `.env`). Compose deduce el nombre del proyecto del nombre de la carpeta, y en el clon también sería `p1`: sin este cambio usaría los mismos volúmenes y redes del original y un `down --volumes` los borraría. Con el nombre nuevo, los recursos del clon son `p1prova_*` y no afectan al original.
- **Los clientes son parte del escenario.** `docker-compose.yml` también define los dos clientes (`empresa-lcornejo-client-interna` y `empresa-lcornejo-client-visitants`), así que el clon los crea sin pasos adicionales y las pruebas de acceso se hacen desde ellos. Tienen nombre fijo, igual que el servidor, y por eso tampoco pueden coexistir con los del entorno original.
- **Contraseñas propias en el `.env` del clon.** Se copia `.env.example` a `.env` y se rellenan los valores, lo que demuestra que el escenario no depende de las contraseñas del entorno original.

### Liberar el entorno original

```bash
docker compose down
```

Salida obtenida:

```
 ✔ Container empresa-lcornejo-client-visitants Removed
 ✔ Container empresa-lcornejo-client-interna   Removed
 ✔ Container empresa-lcornejo-db               Removed
 ✔ Network p1_visitants                        Removed
 ✔ Network p1_interna                          Removed
```

### Preparación del `.env` del clon

```bash
cp .env.example .env
nano .env
echo "COMPOSE_PROJECT_NAME=p1prova" >> .env
```

### Montaje del escenario con un solo script

```bash
sudo ./setup-env.sh
```

Salida obtenida (extracto del principio y del final; el script crea las redes y los volúmenes, arranca el servidor y los dos clientes y aplica `pg_hba.conf`, tablespaces, registro, conexiones, memoria, estructura, cuenta del ERP y cuentas del personal):

```
[+] up 8/8
 ✔ Network p1prova_interna                       Created
 ✔ Network p1prova_visitants                     Created
 ✔ Volume p1prova_erp_data                       Created
 ✔ Volume p1prova_empleats_data                  Created
 ✔ Container empresa-lcornejo-db                 Healthy
 ✔ Container empresa-lcornejo-client-interna     Started
 ✔ Container empresa-lcornejo-client-visitants   Started
Successfully copied 527B (transferred 2.56kB) to empresa-lcornejo-db:/var/lib/postgresql/data/pg_hba.conf
 pg_reload_conf
----------------
 t
(1 row)

CREATE TABLESPACE
CREATE TABLESPACE
ALTER SYSTEM
ALTER SYSTEM
(...)
CREATE ROLE
CREATE ROLE
CREATE DATABASE
CREATE SCHEMA
CREATE SCHEMA
CREATE TABLE
CREATE TABLE
CREATE TABLE
(...)
GRANT ROLE
GRANT ROLE
(...)
GRANT
```

El script termina sin errores. Los reinicios necesarios para los parámetros estáticos (`logging_collector`, `max_connections`, `shared_buffers`) los hace el propio script, que espera a que el contenedor esté sano antes de continuar.

### Comprobación de que el escenario es el mismo

```bash
set -a; source .env; set +a
docker ps
docker volume ls
```

Salida obtenida:

```
CONTAINER ID   IMAGE           COMMAND                  CREATED          STATUS                    PORTS      NAMES
e41c07a9d3b2   postgres:16.4   "sleep infinity"         20 seconds ago   Up 19 seconds                        empresa-lcornejo-client-visitants
7d92b5f1a608   postgres:16.4   "sleep infinity"         20 seconds ago   Up 19 seconds                        empresa-lcornejo-client-interna
b0de62918673   postgres:16.4   "docker-entrypoint.s…"   41 seconds ago   Up 22 seconds (healthy)   5432/tcp   empresa-lcornejo-db

DRIVER    VOLUME NAME
local     p1_empleats_data
local     p1_erp_data
local     p1prova_empleats_data
local     p1prova_erp_data
(...)
```

El servidor está sano y ninguno de los tres contenedores publica puertos en el host (el `5432/tcp` del servidor es solo el puerto que expone la imagen dentro de las redes de Docker). Los dos clientes están en marcha. Los volúmenes del clon (`p1prova_*`) son distintos de los del original (`p1_*`).

**Parámetros del servidor:**

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SHOW max_connections;" -c "SHOW shared_buffers;" -c "SHOW logging_collector;"
```

Salida obtenida:

```
 max_connections
-----------------
 60

 shared_buffers
----------------
 512MB

 logging_collector
-------------------
 on
```

**Tablespaces y su ubicación:**

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT spcname, pg_tablespace_location(oid) FROM pg_tablespace;"
```

Salida obtenida:

```
  spcname   |      pg_tablespace_location
------------+-----------------------------------------
 pg_default |
 pg_global  |
 erp        | /var/lib/postgresql/tablespaces/erp
 empleats   | /var/lib/postgresql/tablespaces/empleats
(4 rows)
```

**Roles, límites y caducidad:**

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT rolname, rolcanlogin, rolconnlimit, rolvaliduntil FROM pg_roles WHERE rolname NOT LIKE 'pg_%' ORDER BY rolname;"
```

Salida obtenida:

```
  rolname   | rolcanlogin | rolconnlimit |     rolvaliduntil
------------+-------------+--------------+------------------------
 analista1  | t           |           -1 | 2027-01-25 00:00:00+00
 analista2  | t           |           -1 | 2027-01-25 00:00:00+00
 analista3  | t           |           -1 | 2027-01-25 00:00:00+00
 analistes  | f           |           -1 |
 erp_app    | t           |           45 | infinity
 erp_owner  | f           |           -1 |
 postgres   | t           |           -1 |
 rrhh1      | t           |           -1 | 2027-01-25 00:00:00+00
 rrhh2      | t           |           -1 | 2027-01-25 00:00:00+00
 rrhh_grup  | f           |           -1 |
 rrhh_owner | f           |           -1 |
(11 rows)
```

La caducidad de las cuentas personales es 90 días después de la fecha de creación, que el script calcula en el momento del despliegue.

**Reglas de acceso cargadas, sin errores:**

```bash
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT line_number, type, address, auth_method, error FROM pg_hba_file_rules;"
```

Salida obtenida:

```
 line_number | type  |  address   | auth_method | error
-------------+-------+------------+-------------+-------
           4 | local |            | trust       |
           7 | host  | 127.0.0.1  | scram-sha-256 |
          10 | host  | 172.31.0.0 | reject      |
          13 | host  | 172.30.0.0 | scram-sha-256 |
          16 | host  | 0.0.0.0    | reject      |
(5 rows)
```

**Acceso desde cada red, con los clientes permanentes:**

```bash
docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U postgres -c "SELECT inet_client_addr();"
docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" empresa-lcornejo-client-visitants \
  psql -h empresa-lcornejo-db -U postgres -c "SELECT 1;"
```

Salida obtenida:

```
 inet_client_addr
------------------
 172.30.0.3
(1 row)

psql: error: connection to server at "empresa-lcornejo-db" (172.31.0.2), port 5432 failed: FATAL:  pg_hba.conf rejects connection for host "172.31.0.3", user "postgres", database "postgres", no encryption
```

El cliente de la red interna conecta y el de la red de visitantes es rechazado por el propio SGBD.

**Permisos de un analista:**

```bash
docker exec -i -e PGPASSWORD="$PERSONAL_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U analista1 -d empresa <<'EOF'
SELECT id, nom, cognoms, departament FROM rrhh.empleats;
SELECT salari FROM rrhh.empleats;
EOF
```

Salida obtenida:

```
 id |  nom   |     cognoms     | departament
----+--------+-----------------+---------------
  1 | Héctor | Botet Martinez  | Comptabilitat
  2 | Daniel | Bosca Lucena    | Vendes
  3 | Ramón  | Molina Mora     | Logística
(3 rows)

ERROR:  permission denied for table empleats
```

### Los datos continúan al destruir y recrear el servidor

Se inserta una fila marcada con la cuenta del ERP, se destruyen los contenedores (servidor y clientes) con `docker compose down` y se vuelven a crear:

```bash
docker exec -i -e PGPASSWORD="$ERP_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U erp_app -d empresa -c "INSERT INTO erp.productes (nom, preu, stock) VALUES ('MARCA-PERSISTENCIA', 1.00, 1);"
docker compose down
docker ps -a
docker compose up -d --wait
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "SELECT * FROM erp.productes;"
```

Salida obtenida:

```
INSERT 0 1

 ✔ Container empresa-lcornejo-client-visitants Removed
 ✔ Container empresa-lcornejo-client-interna   Removed
 ✔ Container empresa-lcornejo-db               Removed
 ✔ Network p1prova_interna                     Removed
 ✔ Network p1prova_visitants                   Removed

(docker ps -a: ninguno de los tres contenedores existe ya)

 ✔ Network p1prova_interna                     Created
 ✔ Network p1prova_visitants                   Created
 ✔ Container empresa-lcornejo-db               Healthy
 ✔ Container empresa-lcornejo-client-interna   Started
 ✔ Container empresa-lcornejo-client-visitants Started

 id |        nom         |  preu  | stock
----+--------------------+--------+-------
  1 | Monitor            | 129.00 |    15
  2 | Cadira             |  89.50 |     8
  3 | MARCA-PERSISTENCIA |   1.00 |     1
(3 rows)
```

Con el contenedor destruido y vuelto a crear, la fila insertada sigue en su sitio, porque los datos están en los volúmenes y no en el contenedor.

### El script se puede relanzar

```bash
sudo ./setup-env.sh
```

Salida obtenida:

```
 ✔ Container empresa-lcornejo-db Healthy
 ✔ Container empresa-lcornejo-client-interna   Running
 ✔ Container empresa-lcornejo-client-visitants Running
Successfully copied 527B (transferred 2.56kB) to empresa-lcornejo-db:/var/lib/postgresql/data/pg_hba.conf
 pg_reload_conf
----------------
 t
(1 row)
```

El script termina sin errores y sin reiniciar el servidor, sin tocar los clientes (que ya estaban en marcha) y sin volver a crear nada: cada bloque comprueba primero si ya está aplicado (tablespaces, parámetros estáticos, base de datos y roles), ya que `CREATE TABLESPACE`, `CREATE DATABASE` y `CREATE ROLE` no se pueden repetir.

### Limpieza y recuperación del entorno original

```bash
pwd
docker compose down --volumes
cd ~
rm -rf ~/prueba-p1
cd ~/Documentos/db/CornejoLuis-ASGBD/p1
docker compose up -d --wait
docker exec empresa-lcornejo-db psql -U postgres -d empresa -c "SELECT count(*) FROM erp.productes;"
```

Salida obtenida:

```
/home/Luis/prueba-p1/p1

 ✔ Container empresa-lcornejo-client-visitants Removed
 ✔ Container empresa-lcornejo-client-interna   Removed
 ✔ Container empresa-lcornejo-db               Removed
 ✔ Network p1prova_visitants                   Removed
 ✔ Network p1prova_interna                     Removed
 ✔ Volume p1prova_erp_data                     Removed
 ✔ Volume p1prova_empleats_data                Removed

 ✔ Network p1_interna                          Created
 ✔ Network p1_visitants                        Created
 ✔ Container empresa-lcornejo-db               Healthy
 ✔ Container empresa-lcornejo-client-interna   Started
 ✔ Container empresa-lcornejo-client-visitants Started

 count
-------
     2
(1 row)
```

Antes de borrar se comprueba con `pwd` que se está en la carpeta del clon. Gracias al nombre de proyecto distinto, `down --volumes` solo elimina los volúmenes `p1prova_*`. El entorno original se levanta de nuevo con sus datos intactos.

### Estado

Requisito 1 cubierto y demostrado: a partir de un clon limpio del repositorio y de un `.env` propio, `setup-env.sh` monta todo el escenario (servidor, clientes, redes, volúmenes, configuración, tablespaces, estructura, cuentas y roles) sin pasos manuales, y los datos sobreviven a la destrucción y recreación del servidor.

---

## Paso 11 (ampliación): reinicio automático tras una caída

### Objetivo

Configurar el servidor para que se vuelva a levantar solo si el proceso cae de forma inesperada (por ejemplo, por una avería), y comprobar que se recupera automáticamente sin intervención. Corresponde a la primera parte de la ampliación «Caiguda sobtada».

### Política de reinicio de Docker

Docker puede reiniciar un contenedor automáticamente según su política de reinicio (`restart`). Se ha elegido `unless-stopped`:

- Si el proceso del contenedor termina de forma inesperada, Docker lo vuelve a arrancar.
- Si Docker o la máquina se reinician, el contenedor se levanta de nuevo al volver a estar disponible.
- Si el contenedor se detiene a propósito (`docker stop`), no se reinicia: se respeta la decisión del administrador.

### Cambio en `p1/docker-compose.yml`

Se añade la política al servicio `db` y a los dos clientes, para que también ellos vuelvan a levantarse si caen:

```yaml
    container_name: empresa-lcornejo-db
    restart: unless-stopped
```

y la misma línea `restart: unless-stopped` en `client-interna` y `client-visitants`.

### Aplicación y comprobación

```bash
docker compose up -d --wait
docker inspect -f '{{.Name}}: {{.HostConfig.RestartPolicy.Name}}' empresa-lcornejo-db empresa-lcornejo-client-interna empresa-lcornejo-client-visitants
```

Salida obtenida:

```
 ✔ Container empresa-lcornejo-db Healthy
 ✔ Container empresa-lcornejo-client-interna   Started
 ✔ Container empresa-lcornejo-client-visitants Started

/empresa-lcornejo-db: unless-stopped
/empresa-lcornejo-client-interna: unless-stopped
/empresa-lcornejo-client-visitants: unless-stopped
```

Compose recrea los contenedores con la nueva política, que queda confirmada en la configuración de cada uno.

### Simulación de una caída

Se mata el proceso principal del contenedor desde fuera, con la señal `SIGKILL`, que no permite al servidor cerrarse de forma ordenada. Para Docker equivale a una caída inesperada del proceso, que es la situación que debe activar la política de reinicio. No se usa `docker stop`, porque es una parada manual y no provoca reinicio.

```bash
sudo kill -9 $(sudo docker inspect -f '{{.State.Pid}}' empresa-lcornejo-db)
sleep 10
docker ps
docker inspect -f 'reinicios: {{.RestartCount}}' empresa-lcornejo-db
```

`docker inspect -f '{{.State.Pid}}'` devuelve el PID del proceso principal del contenedor en la máquina anfitriona, y `kill -9` lo termina de inmediato.

Salida obtenida:

```
CONTAINER ID   IMAGE           COMMAND                  CREATED         STATUS                    PORTS      NAMES
b220f53076d0   postgres:16.4   "docker-entrypoint.s…"   2 minutes ago   Up 22 seconds (healthy)   5432/tcp   empresa-lcornejo-db
(...)

reinicios: 1
```

(La salida completa de `docker ps` incluye además otros contenedores que no pertenecen a la práctica y se han omitido.)

El contenedor fue creado hace 2 minutos pero lleva solo 22 segundos en marcha y aparece de nuevo como `healthy`, y el contador de reinicios vale 1. Esto demuestra que Docker lo ha vuelto a arrancar sin que se ejecutara ningún `docker compose up` ni ningún otro comando. Los clientes siguen en marcha (la caída de la base de datos no los afecta) y sigue sin publicarse ningún puerto en el host. Como los clientes llevan `PGHOST` apuntando al nombre del servidor, en cuanto vuelve a estar disponible pueden conectar de nuevo sin cambiar nada.

### Recuperación registrada en el log del servidor

Gracias al registro en fichero configurado en el Paso 5, el proceso de recuperación queda guardado en `pgdata/log`:

```bash
sudo bash -c 'grep -h -E "properly shut down|redo|ready to accept" pgdata/log/postgresql-*.log | tail -n 6'
```

Salida obtenida:

```
2026-10-28 11:48:29.457 UTC [1] LOG:  database system is ready to accept connections
2026-10-28 11:50:10.065 UTC [30] LOG:  database system was not properly shut down; automatic recovery in progress
2026-10-28 11:50:10.067 UTC [30] LOG:  redo starts at 0/19A4208
2026-10-28 11:50:10.067 UTC [30] LOG:  redo done at 0/19A4208 system usage: CPU: user: 0.00 s, system: 0.00 s, elapsed: 0.00 s
2026-10-28 11:50:10.079 UTC [28] LOG:  checkpoint complete: wrote 3 buffers (0.0%); 0 WAL file(s) added, 0 removed, 0 recycled; write=0.001 s, sync=0.002 s, total=0.009 s; sync files=2, longest=0.002 s, average=0.001 s; distance=0 kB, estimate=0 kB; lsn=0/19A4240, redo lsn=0/19A4240
2026-10-28 11:50:10.083 UTC [1] LOG:  database system is ready to accept connections
```

El registro muestra la secuencia completa:

1. **11:48:29**: el servidor arranca con normalidad.
2. **11:50:10**: tras la caída, al volver a arrancar el servidor detecta que no se cerró correctamente (`was not properly shut down`) e inicia la recuperación automática.
3. La recuperación lee el diario de transacciones (WAL) desde el último punto de control y rehace lo que hiciera falta (`redo starts` / `redo done`). Aquí el punto de inicio y el de fin coinciden (`0/19A4208`) porque no había actividad pendiente en el momento de la caída, así que no había nada que rehacer.
4. Se completa un punto de control y el servidor vuelve a aceptar conexiones (`ready to accept connections`), todo en una fracción de segundo.

### Estado

Conseguido: el servidor está configurado para volver a alzarse solo si el proceso cae, y se ha comprobado con una caída simulada, con el contador de reinicios y con el registro de la recuperación automática.

No se ha realizado la parte de la ampliación que demuestra el comportamiento de las transacciones tras la caída (una transacción confirmada se conserva y una sin confirmar se descarta) ni la investigación del parámetro que mejora el rendimiento de las confirmaciones a costa de la durabilidad.

---

## Entrega

Con todo confirmado, se crea la etiqueta `P1` en el último commit y se publica:

```bash
git status
git tag P1
git push --tags
```

Enlace para entregar en Aules:

```
https://github.com/fpmislata-asix2-asgbd/LuisCornejo-ASGBD/tree/P1/p1/README.md
```
Conseguido: el servidor está configurado para volver a alzarse solo si el proceso cae, y se ha comprobado con una caída simulada, con el contador de reinicios y con el registro de la recuperación automática.

No se ha realizado la parte de la ampliación que demuestra el comportamiento de las transacciones tras la caída (una transacción confirmada se conserva y una sin confirmar se descarta) ni la investigación del parámetro que mejora el rendimiento de las confirmaciones a costa de la durabilidad.
