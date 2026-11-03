#!/usr/bin/env bash
# comprobar.sh: menú interactivo para comprobar la práctica paso a paso.
#
# Uso (desde p1/):
#   sudo ./comprobar.sh          menú interactivo (eliges paso y, dentro, una comprobación o todas)
#   sudo ./comprobar.sh 3        todas las comprobaciones del paso 3
#   sudo ./comprobar.sh 3.2 5.1  solo la comprobación 2 del paso 3 y la 1 del paso 5
#   sudo ./comprobar.sh todo     todos los pasos (sin las pruebas marcadas con *)
#
# Cada comprobación enseña el comando y la salida literal de psql/docker, tal cual
# (tablas con su formato original), y debajo el veredicto: healthy (verde) o ERROR (rojo).
# Las pruebas que escribirían datos se ejecutan dentro de una transacción con ROLLBACK.
# Las marcadas con * saturan conexiones, relanzan scripts o reinician el servidor y piden confirmación.
cd "$(dirname "$0")" || exit 1

C=empresa-lcornejo-db
CI=empresa-lcornejo-client-interna
CV=empresa-lcornejo-client-visitants
TS=/var/lib/postgresql/tablespaces

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    VERDE=$'\033[32m'; ROJO=$'\033[31m'; AMARILLO=$'\033[33m'; GRIS=$'\033[2m'
    NEGRITA=$'\033[1m'; RESET=$'\033[0m'
else
    VERDE=""; ROJO=""; AMARILLO=""; GRIS=""; NEGRITA=""; RESET=""
fi

if ! docker info >/dev/null 2>&1; then
    printf '%sNo se puede usar Docker. Ejecuta el script con sudo: sudo ./comprobar.sh%s\n' "$ROJO" "$RESET" >&2
    exit 1
fi

if [ -f .env ]; then set -a; source .env; set +a; fi

TOTAL=0; ERRORES=0; MODO_TODO=0
SESION_TOTAL=0; SESION_ERRORES=0

# ---------------------------------------------------------------------------
# Utilidades
# ---------------------------------------------------------------------------

titulo() { printf '\n%s== %s ==%s\n' "$NEGRITA" "$1" "$RESET"; }
aviso()  { printf '%s%s%s\n' "$AMARILLO" "$1" "$RESET"; }

confirmar() {
    local r
    [ -t 0 ] || return 1
    read -rp "$1 [s/N] " r
    [[ "$r" =~ ^[sSyY]$ ]]
}

# Sustituye los nombres de contenedor para enseñar el comando tal cual se escribiría
mostrable() {
    local s="$1"
    s=${s//\$CI/$CI}; s=${s//\$CV/$CV}; s=${s//\$C/$C}
    printf '%s' "$s"
}

# casa "patrón" "salida": un patrón normal es una expresión regular (grep -E) por línea;
#   "!patrón"  no debe aparecer en ninguna línea
#   "Z:patrón" expresión (grep -P) sobre toda la salida, para comprobar el orden entre líneas
casa() {
    local p="$1" out="$2"
    case "$p" in
        '!'*) ! printf '%s\n' "$out" | grep -qE -- "${p#!}" ;;
        Z:*)  printf '%s\n' "$out" | grep -Pzq -- "${p#Z:}" ;;
        *)    printf '%s\n' "$out" | grep -qE -- "$p" ;;
    esac
}

# _veredicto "descripción" "patrones separados por @@" "comando mostrado" "salida"
_veredicto() {
    local desc="$1" re="$2" shown="$3" out="$4" rest p fallo=""
    TOTAL=$((TOTAL + 1)); SESION_TOTAL=$((SESION_TOTAL + 1))
    printf '\nCheckeando %s ...\n' "$desc"
    printf '%s$ %s%s\n' "$GRIS" "$shown" "$RESET"
    if [ -n "$out" ]; then
        printf '%s\n' "$out"
    else
        printf '%s(sin salida)%s\n' "$GRIS" "$RESET"
    fi
    rest="$re@@"
    while [ -n "$rest" ]; do
        p=${rest%%@@*}; rest=${rest#*@@}
        [ -z "$p" ] && continue
        if ! casa "$p" "$out"; then
            case "$p" in
                '!'*) fallo="aparece algo que no debería (/${p#!}/)" ;;
                Z:*)  fallo="el orden esperado no se cumple (/${p#Z:}/)" ;;
                *)    fallo="no aparece lo esperado (/$p/)" ;;
            esac
            break
        fi
    done
    if [ -z "$fallo" ]; then
        printf '%shealthy%s\n' "$VERDE" "$RESET"
    else
        printf '%sERROR: %s%s\n' "$ROJO" "$fallo" "$RESET"
        ERRORES=$((ERRORES + 1)); SESION_ERRORES=$((SESION_ERRORES + 1))
    fi
}

# prueba "descripción" "patrones" "comando de shell"
prueba() {
    local out
    out=$(eval "$3" 2>&1)
    _veredicto "$1" "$2" "$(mostrable "$3")" "$out"
}

# prueba_sql "descripción" "patrones" "consulta" [base_de_datos]   (como postgres, por el socket)
prueba_sql() {
    local db="${4:-postgres}" out
    out=$(docker exec "$C" psql -U postgres -d "$db" -c "$3" 2>&1)
    _veredicto "$1" "$2" "docker exec $C psql -U postgres -d $db -c \"$3\"" "$out"
}

# prueba_cli "descripción" "patrones" cliente usuario variable_contraseña "consulta" [base_de_datos]
prueba_cli() {
    local cli="$3" user="$4" pwvar="$5" q="$6" db="${7:-empresa}" out
    out=$(docker exec -e PGPASSWORD="${!pwvar}" "$cli" psql -h "$C" -U "$user" -d "$db" -c "$q" 2>&1)
    _veredicto "$1" "$2" "docker exec -e PGPASSWORD=\"\$$pwvar\" $cli psql -h $C -U $user -d $db -c \"$q\"" "$out"
}

resumen_sesion() {
    printf '\n'
    if [ "$SESION_ERRORES" -eq 0 ]; then
        printf '%s%sResultado: %d/%d comprobaciones healthy%s\n' "$NEGRITA" "$VERDE" "$SESION_TOTAL" "$SESION_TOTAL" "$RESET"
    else
        printf '%s%sResultado: %d de %d comprobaciones han fallado%s\n' "$NEGRITA" "$ROJO" "$SESION_ERRORES" "$SESION_TOTAL" "$RESET"
    fi
}

detectar_redes() {
    local r
    NET_INT=""; NET_VIS=""
    for r in $(docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$C" 2>/dev/null); do
        case "$r" in
            *_interna) NET_INT=$r ;;
            *_visitants) NET_VIS=$r ;;
        esac
    done
}

# Los listados de roles/tablas del personal que se repiten en varios pasos
PERSONAL="'rrhh1','rrhh2','analista1','analista2','analista3'"

# ---------------------------------------------------------------------------
# Paso 1: repositorio y primer servidor
# ---------------------------------------------------------------------------
PASO_1="Repositorio y primer servidor"
CHECKS_1=(
  "Contenedor en marcha y sano|c1_1"
  "Ningún puerto publicado en el host|c1_2"
  "Versión de PostgreSQL (16.4)|c1_3"
  "Imagen con versión fijada, no latest|c1_4"
  "Existen .env y .env.example|c1_5"
  "Git ignora .env y pgdata|c1_6"
  "Las contraseñas reales no están en ficheros versionados|c1_7"
)
c1_1() { prueba "el contenedor está en marcha y sano" '\(healthy\)' "docker ps --filter name=\$C"; }
c1_2() { prueba "ningún puerto publicado en el host" '^$' "docker port \$C"; }
c1_3() { prueba_sql "la versión de PostgreSQL es la fijada (16.4)" 'PostgreSQL 16\.4' "SELECT version();"; }
c1_4() { prueba "la imagen tiene la versión fijada" '^postgres:16\.4$' "docker inspect -f '{{.Config.Image}}' \$C"; }
c1_5() { prueba "existen la plantilla .env.example y el .env real" '\.env$@@\.env\.example$' "ls -la .env .env.example"; }
c1_6() { prueba "Git ignora .env y pgdata" '\.env@@pgdata' "git check-ignore -v .env pgdata"; }
c1_7() {
    prueba "ningún fichero versionado contiene las contraseñas reales" '^$' \
        "grep -rIl --exclude-dir=pgdata --exclude-dir=.git --exclude=.env -e \"\$POSTGRES_PASSWORD\" -e \"\$ERP_PASSWORD\" -e \"\$PERSONAL_PASSWORD\" .."
}

# ---------------------------------------------------------------------------
# Paso 2: volúmenes, redes y clientes
# ---------------------------------------------------------------------------
PASO_2="Volúmenes, redes y clientes"
CHECKS_2=(
  "Subredes de las dos redes|c2_1"
  "El servidor está en las dos redes|c2_2"
  "Cada cliente solo en su red|c2_3"
  "Montajes del servidor (datos y tablespaces)|c2_4"
  "Propietario de los directorios de tablespaces|c2_5"
  "El directorio de datos está en el host|c2_6"
  "Los tres contenedores en marcha, sin puertos|c2_7"
)
c2_1() {
    detectar_redes
    prueba "subred de la red interna y de la de visitantes" '172\.30\.0\.0/24@@172\.31\.0\.0/24' \
        "docker network inspect $NET_INT $NET_VIS --format '{{.Name}}: {{(index .IPAM.Config 0).Subnet}}'"
}
c2_2() {
    prueba "el servidor tiene una IP en cada red" '_interna 172\.30\.0\.@@_visitants 172\.31\.0\.' \
        "docker inspect -f '{{range \$k,\$v := .NetworkSettings.Networks}}{{\$k}} {{\$v.IPAddress}}{{\"\\n\"}}{{end}}' \$C"
}
c2_3() {
    prueba "cada cliente está solo en su red" '_interna=172\.30\.0\.[0-9]+ $@@_visitants=172\.31\.0\.[0-9]+ $@@!_interna=.*_visitants=@@!_visitants=.*_interna=' \
        "docker inspect -f '{{.Name}}: {{.State.Status}} {{range \$k,\$v := .NetworkSettings.Networks}}{{\$k}}={{\$v.IPAddress}} {{end}}' \$CI \$CV"
}
c2_4() {
    prueba "tres montajes: datos (bind) y los dos tablespaces (volume)" 'bind +/var/lib/postgresql/data@@volume .*/erp@@volume .*/empleats' \
        "docker inspect -f '{{range .Mounts}}{{.Type}} {{.Name}} {{.Destination}}{{\"\\n\"}}{{end}}' \$C"
}
c2_5() {
    prueba "los directorios de los tablespaces pertenecen a postgres" 'postgres postgres .*/erp$@@postgres postgres .*/empleats$' \
        "docker exec \$C ls -ld $TS/erp $TS/empleats"
}
c2_6() { prueba "pgdata contiene los ficheros del servidor" 'postgresql\.conf@@base@@pg_wal' "ls pgdata"; }
c2_7() {
    prueba "los tres contenedores están en marcha" "$C@@$CI@@$CV" "docker ps"
    prueba "ninguno publica puertos" '^$' "docker port \$C; docker port \$CI; docker port \$CV"
}

# ---------------------------------------------------------------------------
# Paso 3: rechazo de la red de visitantes
# ---------------------------------------------------------------------------
PASO_3="Rechazo de la red de visitantes (pg_hba.conf)"
CHECKS_3=(
  "listen_addresses|c3_1"
  "Reglas cargadas, sin errores|c3_2"
  "Orden de las reglas: reject de visitantes antes que la interna|c3_3"
  "El cliente de la red interna conecta|c3_4"
  "El cliente de visitantes es rechazado por el SGBD|c3_5"
)
c3_1() { prueba_sql "en qué interfaces escucha el servidor" '\*' "SHOW listen_addresses;"; }
c3_2() {
    prueba_sql "reglas de pg_hba.conf cargadas, sin errores" \
        '\(5 rows\)@@127\.0\.0\.1 *\| *scram-sha-256@@172\.31\.0\.0 *\| *reject@@172\.30\.0\.0 *\| *scram-sha-256@@0\.0\.0\.0 *\| *reject' \
        "SELECT line_number, type, address, auth_method, error FROM pg_hba_file_rules;"
    prueba_sql "ninguna regla con error (si la hubiera, PostgreSQL mantendría la configuración anterior)" '^ *0$' \
        "SELECT count(*) AS reglas_con_error FROM pg_hba_file_rules WHERE error IS NOT NULL;"
}
c3_3() {
    prueba_sql "la regla reject de visitantes va antes que la de la red interna" \
        'Z:172\.31\.0\.0[^\n]*reject[\s\S]*172\.30\.0\.0[^\n]*scram-sha-256' \
        "SELECT line_number, address, auth_method FROM pg_hba_file_rules WHERE address IN ('172.31.0.0','172.30.0.0') ORDER BY line_number;"
}
c3_4() {
    prueba_cli "el cliente de la red interna conecta" '172\.30\.0\.[0-9]+ *\| *postgres' \
        "$CI" postgres POSTGRES_PASSWORD "SELECT inet_client_addr(), current_user;" postgres
}
c3_5() {
    prueba "el cliente de visitantes es rechazado por pg_hba.conf (el servidor responde)" \
        'pg_hba\.conf rejects connection for host "172\.31\.0\.@@!timed out@@!No route' \
        "docker exec -e PGPASSWORD=\"\$POSTGRES_PASSWORD\" \$CV psql -h \$C -U postgres -c 'SELECT inet_client_addr(), current_user;'"
}

# ---------------------------------------------------------------------------
# Paso 4: tablespaces
# ---------------------------------------------------------------------------
PASO_4="Tablespaces"
CHECKS_4=(
  "Tablespaces creados y su ubicación|c4_1"
  "Propietario de los tablespaces|c4_2"
  "Cada tablespace en un volumen distinto|c4_3"
  "Propietario del directorio en el sistema de ficheros|c4_4"
)
c4_1() {
    prueba_sql "tablespaces erp y empleats en su ubicación" \
        "erp *\\| */var/lib/postgresql/tablespaces/erp@@empleats *\\| */var/lib/postgresql/tablespaces/empleats" \
        "SELECT spcname, pg_tablespace_location(oid) AS ubicacion FROM pg_tablespace ORDER BY spcname;"
}
c4_2() { prueba_sql "propietario de los tablespaces" 'erp *\| *postgres@@empleats *\| *postgres' "SELECT spcname, pg_get_userbyid(spcowner) AS propietario FROM pg_tablespace ORDER BY spcname;"; }
c4_3() { prueba "volúmenes de Docker de cada tablespace" 'erp_data@@empleats_data' "docker volume ls"; }
c4_4() { prueba "los directorios pertenecen al usuario postgres" 'postgres postgres .*/erp$@@postgres postgres .*/empleats$' "docker exec \$C ls -ld $TS/erp $TS/empleats"; }

# ---------------------------------------------------------------------------
# Paso 5: log persistente
# ---------------------------------------------------------------------------
PASO_5="Log persistente"
CHECKS_5=(
  "logging_collector activado|c5_1"
  "log_connections activado|c5_2"
  "Fichero de log actual|c5_3"
  "El log está en el host (pgdata/log)|c5_4"
  "Un intento rechazado de visitantes queda en el log|c5_5"
  "Las conexiones aceptadas también se registran|c5_6"
)
c5_1() { prueba_sql "logging_collector" '^ *on$' "SHOW logging_collector;"; }
c5_2() { prueba_sql "log_connections" '^ *on$' "SHOW log_connections;"; }
c5_3() { prueba_sql "fichero de log en uso" 'log/postgresql-.*\.log' "SELECT pg_current_logfile();"; }
c5_4() { prueba "ficheros de log en el host" 'postgresql-.*\.log' "ls -l pgdata/log"; }
c5_5() {
    docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" "$CV" psql -h "$C" -U postgres -c 'SELECT 1' >/dev/null 2>&1
    sleep 1
    prueba "el intento rechazado de visitantes aparece en el log" 'rejects connection for host "172\.31\.0\.' \
        "grep -h rejects pgdata/log/postgresql-*.log | tail -n 3"
}
c5_6() {
    docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" "$CI" psql -h "$C" -U postgres -c 'SELECT 1' >/dev/null 2>&1
    sleep 1
    prueba "las conexiones aceptadas aparecen en el log" 'connection authorized' \
        "grep -h 'connection authorized' pgdata/log/postgresql-*.log | tail -n 3"
}

# ---------------------------------------------------------------------------
# Paso 6: conexiones máximas
# ---------------------------------------------------------------------------
PASO_6="Conexiones máximas"
CHECKS_6=(
  "max_connections|c6_1"
  "superuser_reserved_connections|c6_2"
  "Contexto de los parámetros (requieren reinicio)|c6_3"
  "* Prueba de saturación (57 sesiones)|c6_4"
)
c6_1() { prueba_sql "max_connections = 60" '^ *60$' "SHOW max_connections;"; }
c6_2() { prueba_sql "superuser_reserved_connections = 3 (quedan 57 para usuarios normales)" '^ *3$' "SHOW superuser_reserved_connections;"; }
c6_3() {
    prueba_sql "max_connections es estático y no hay reinicio pendiente" 'max_connections *\| *60 *\| *postmaster *\| *f' \
        "SELECT name, setting, context, pending_restart FROM pg_settings WHERE name IN ('max_connections','superuser_reserved_connections') ORDER BY name;"
}
c6_4() {
    [ "$MODO_TODO" = 1 ] && { aviso "(prueba de saturación omitida en el modo 'todo')"; return; }
    confirmar "¿Probar el límite? Abre 57 sesiones con analista1 durante ~25 s y comprueba que la siguiente se rechaza" || return
    docker exec "$C" bash -c '
        for i in $(seq 1 57); do
            psql -U analista1 -d empresa -c "SELECT pg_sleep(25)" >/dev/null 2>&1 &
        done
        wait' >/dev/null 2>&1 &
    sleep 7
    prueba "con las 57 plazas normales ocupadas, un usuario normal es rechazado" 'remaining connection slots|too many clients' \
        "docker exec \$C psql -U analista1 -d empresa -c 'SELECT 1'"
    prueba "el administrador (superusuario) sigue pudiendo entrar" '\(1 row\)' \
        "docker exec \$C psql -U postgres -c 'SELECT 1'"
    aviso "Esperando a que terminen las sesiones de prueba..."
    wait
}

# ---------------------------------------------------------------------------
# Paso 7: memoria
# ---------------------------------------------------------------------------
PASO_7="Memoria y límite del contenedor"
CHECKS_7=(
  "shared_buffers|c7_1"
  "work_mem|c7_2"
  "maintenance_work_mem|c7_3"
  "Qué parámetro necesita reinicio y cuál recarga|c7_4"
  "Límite de memoria de los contenedores|c7_5"
  "Uso real de memoria|c7_6"
)
c7_1() { prueba_sql "shared_buffers = 512MB" '^ *512MB$' "SHOW shared_buffers;"; }
c7_2() { prueba_sql "work_mem = 6MB" '^ *6MB$' "SHOW work_mem;"; }
c7_3() { prueba_sql "maintenance_work_mem = 64MB" '^ *64MB$' "SHOW maintenance_work_mem;"; }
c7_4() {
    prueba_sql "work_mem (user) se cambia con recarga; shared_buffers (postmaster) requiere reinicio" \
        '^ *shared_buffers *\| *65536 *\| *8kB *\| *postmaster *\| *f@@^ *work_mem *\| *6144 *\| *kB *\| *user *\| *f@@^ *maintenance_work_mem *\| *65536 *\| *kB' \
        "SELECT name, setting, unit, context, pending_restart FROM pg_settings WHERE name IN ('shared_buffers','work_mem','maintenance_work_mem') ORDER BY name;"
}
c7_5() {
    prueba "límites: servidor 2 GiB y clientes 64 MiB (bytes)" "/$C: 2147483648@@/$CI: 67108864@@/$CV: 67108864" \
        "docker inspect -f '{{.Name}}: {{.HostConfig.Memory}}' \$C \$CI \$CV"
}
c7_6() {
    prueba "uso de memoria frente al límite" 'GiB|MiB' "docker stats --no-stream"
    printf '%sPeor caso calculado: 512 + 60×6×2 + 3×64 = 1424 MB de 2048 MB (margen 624 MB, ≈ 30 %%)%s\n' "$GRIS" "$RESET"
}

# ---------------------------------------------------------------------------
# Paso 8: estructura y cuenta del ERP
# ---------------------------------------------------------------------------
PASO_8="Estructura y cuenta del ERP"
CHECKS_8=(
  "Esquemas y propietarios|c8_1"
  "Tablas, propietarios y tablespaces|c8_2"
  "Índices y tablespaces|c8_3"
  "Propietarios sin LOGIN y cuenta erp_app|c8_4"
  "erp_app lee su tabla desde la red interna|c8_5"
  "erp_app puede insertar (con ROLLBACK)|c8_6"
  "erp_app no puede crear tablas|c8_7"
  "erp_app no puede eliminar tablas|c8_8"
  "erp_app no accede a los empleados|c8_9"
  "erp_app es rechazada desde la red de visitantes|c8_10"
)
c8_1() {
    prueba_sql "esquemas erp y rrhh con sus propietarios" 'erp *\| *erp_owner@@rrhh *\| *rrhh_owner' \
        "SELECT nspname, pg_get_userbyid(nspowner) AS propietario FROM pg_namespace WHERE nspname IN ('erp','rrhh') ORDER BY nspname;" empresa
}
c8_2() {
    prueba_sql "tablas, propietarios y tablespace de cada una" \
        'erp *\| *comandes *\| *erp_owner *\| *erp@@rrhh *\| *empleats *\| *rrhh_owner *\| *empleats@@erp *\| *productes *\| *erp_owner *\| *erp' \
        "SELECT schemaname, tablename, tableowner, tablespace FROM pg_tables WHERE schemaname IN ('erp','rrhh') ORDER BY 1, 2;" empresa
}
c8_3() {
    prueba_sql "índices en el tablespace de su tabla" \
        'comandes_pkey *\| *erp@@empleats_pkey *\| *empleats@@productes_pkey *\| *erp' \
        "SELECT indexname, tablespace FROM pg_indexes WHERE schemaname IN ('erp','rrhh') ORDER BY indexname;" empresa
}
c8_4() {
    prueba_sql "propietarios sin LOGIN; erp_app con LOGIN, 45 conexiones y sin caducidad" \
        'erp_app *\| *t *\| *45 *\| *(infinity)? *$@@erp_owner *\| *f@@rrhh_owner *\| *f' \
        "SELECT rolname, rolcanlogin, rolconnlimit, rolvaliduntil FROM pg_roles WHERE rolname IN ('erp_owner','rrhh_owner','erp_app') ORDER BY rolname;"
}
c8_5() { prueba_cli "erp_app conecta desde la red interna y lee su tabla" '\(1 row\)' "$CI" erp_app ERP_PASSWORD "SELECT count(*) FROM erp.productes;"; }
c8_6() {
    prueba_cli "erp_app puede insertar (dentro de una transacción con ROLLBACK)" 'prueba@@ROLLBACK' \
        "$CI" erp_app ERP_PASSWORD "BEGIN; INSERT INTO erp.productes (nom, preu, stock) VALUES ('prueba', 1, 1) RETURNING nom; ROLLBACK;"
}
c8_7() {
    prueba_cli "erp_app no puede crear tablas en el esquema erp" 'permission denied' "$CI" erp_app ERP_PASSWORD "CREATE TABLE erp.prova_check (id integer);"
    prueba_cli "erp_app no puede crear tablas en public" 'permission denied' "$CI" erp_app ERP_PASSWORD "CREATE TABLE public.prova_check (id integer);"
}
c8_8() { prueba_cli "erp_app no puede eliminar tablas (no es propietaria)" 'must be owner|permission denied' "$CI" erp_app ERP_PASSWORD "DROP TABLE erp.productes;"; }
c8_9() { prueba_cli "erp_app no accede a los datos de empleados" 'permission denied' "$CI" erp_app ERP_PASSWORD "SELECT count(*) FROM rrhh.empleats;"; }
c8_10() {
    prueba "erp_app es rechazada desde la red de visitantes" 'pg_hba\.conf rejects connection' \
        "docker exec -e PGPASSWORD=\"\$ERP_PASSWORD\" \$CV psql -h \$C -U erp_app -d empresa -c 'SELECT 1'"
}

# ---------------------------------------------------------------------------
# Paso 9: cuentas del personal
# ---------------------------------------------------------------------------
PASO_9="Cuentas del personal"
CHECKS_9=(
  "Cuentas y grupos (LOGIN o no)|c9_1"
  "Pertenencia a los grupos|c9_2"
  "Caducidad de las contraseñas (90 días)|c9_3"
  "Sin atributos de administración|c9_4"
  "Analista: lee empleados (sin salario) y el ERP|c9_5"
  "Analista: el salario es rechazado|c9_6"
  "Analista: solo lectura|c9_7"
  "RRHH: ve y modifica salarios, sin acceso al ERP|c9_8"
  "Privilegios por columna (has_column_privilege)|c9_9"
  "Las cuentas del personal son rechazadas desde visitantes|c9_10"
)
c9_1() {
    prueba_sql "cuentas con LOGIN y grupos sin LOGIN" \
        'analista1 *\| *t@@analista2 *\| *t@@analista3 *\| *t@@rrhh1 *\| *t@@rrhh2 *\| *t@@analistes *\| *f@@rrhh_grup *\| *f' \
        "SELECT rolname, rolcanlogin FROM pg_roles WHERE rolname IN ($PERSONAL,'rrhh_grup','analistes') ORDER BY rolname;"
}
c9_2() {
    prueba_sql "cada cuenta es miembro de su grupo" \
        'analistes *\| *analista1@@analistes *\| *analista2@@analistes *\| *analista3@@rrhh_grup *\| *rrhh1@@rrhh_grup *\| *rrhh2' \
        "SELECT g.rolname AS grupo, m.rolname AS miembro FROM pg_auth_members am JOIN pg_roles g ON am.roleid = g.oid JOIN pg_roles m ON am.member = m.oid WHERE g.rolname IN ('rrhh_grup','analistes') ORDER BY 1, 2;"
}
c9_3() {
    prueba_sql "contraseñas vigentes y con caducidad como máximo a 90 días" \
        'analista1 *\|.*\| *t$@@analista2 *\|.*\| *t$@@analista3 *\|.*\| *t$@@rrhh1 *\|.*\| *t$@@rrhh2 *\|.*\| *t$' \
        "SELECT rolname, rolvaliduntil, (rolvaliduntil > now() AND rolvaliduntil <= now() + interval '91 days') AS vigente FROM pg_roles WHERE rolname IN ($PERSONAL) ORDER BY rolname;"
}
c9_4() {
    prueba_sql "ninguna cuenta ni grupo del personal tiene atributos de administración" '(7 rows)@@!\| t( \||$)' \
        "SELECT rolname, rolsuper, rolcreatedb, rolcreaterole, rolreplication FROM pg_roles WHERE rolname IN ($PERSONAL,'rrhh_grup','analistes') ORDER BY rolname;"
}
c9_5() {
    prueba_cli "analista: lee los datos permitidos de empleados" '\([0-9]+ rows?\)' "$CI" analista1 PERSONAL_PASSWORD "SELECT id, nom, cognoms, departament FROM rrhh.empleats;"
    prueba_cli "analista: lee el ERP" '\([0-9]+ rows?\)' "$CI" analista1 PERSONAL_PASSWORD "SELECT * FROM erp.productes;"
}
c9_6() {
    prueba_cli "analista: SELECT salari es rechazado" 'permission denied' "$CI" analista1 PERSONAL_PASSWORD "SELECT salari FROM rrhh.empleats;"
    prueba_cli "analista: SELECT * también (incluye el salario)" 'permission denied' "$CI" analista1 PERSONAL_PASSWORD "SELECT * FROM rrhh.empleats;"
}
c9_7() { prueba_cli "analista: UPDATE rechazado (solo lectura)" 'permission denied' "$CI" analista1 PERSONAL_PASSWORD "UPDATE erp.productes SET stock = stock WHERE false;"; }
c9_8() {
    prueba_cli "RRHH: ve los salarios" 'salari' "$CI" rrhh1 PERSONAL_PASSWORD "SELECT nom, salari FROM rrhh.empleats;"
    prueba_cli "RRHH: puede modificar salarios (con ROLLBACK)" 'UPDATE 1@@ROLLBACK' \
        "$CI" rrhh1 PERSONAL_PASSWORD "BEGIN; UPDATE rrhh.empleats SET salari = salari WHERE id = 1; ROLLBACK;"
    prueba_cli "RRHH: sin acceso al ERP" 'permission denied' "$CI" rrhh1 PERSONAL_PASSWORD "SELECT count(*) FROM erp.productes;"
}
c9_9() {
    prueba_sql "el analista no ve el salario; RRHH sí" ' f *\| *t' \
        "SELECT has_column_privilege('analista1','rrhh.empleats','salari','SELECT') AS salari_analista1, has_column_privilege('rrhh1','rrhh.empleats','salari','SELECT') AS salari_rrhh1;" empresa
}
c9_10() {
    prueba "las cuentas del personal son rechazadas desde la red de visitantes" 'pg_hba\.conf rejects connection' \
        "docker exec -e PGPASSWORD=\"\$PERSONAL_PASSWORD\" \$CV psql -h \$C -U analista1 -d empresa -c 'SELECT 1'"
}

# ---------------------------------------------------------------------------
# Paso 10: reproducibilidad
# ---------------------------------------------------------------------------
PASO_10="Reproducibilidad"
CHECKS_10=(
  "setup-env.sh es ejecutable|c10_1"
  "Qué versiona Git y qué no|c10_2"
  "Los volúmenes existen|c10_3"
  "* Relanzar setup-env.sh (idempotente)|c10_4"
)
c10_1() { prueba "setup-env.sh existe y es ejecutable" '^-rwx' "ls -l setup-env.sh"; }
c10_2() {
    prueba "Git versiona los ficheros necesarios" 'docker-compose\.yml@@setup-env\.sh@@conf/pg_hba\.conf@@\.env\.example' "git ls-files ."
    prueba "Git no versiona .env ni pgdata" '^$' "git ls-files . | grep -E '(^|/)\\.env\$|pgdata/'"
}
c10_3() { prueba "volúmenes de los tablespaces (sobreviven a docker compose down)" 'erp_data@@empleats_data' "docker volume ls"; }
c10_4() {
    [ "$MODO_TODO" = 1 ] && { aviso "(relanzar setup-env.sh omitido en el modo 'todo')"; return; }
    [ -x ./setup-env.sh ] || { aviso "No existe setup-env.sh ejecutable en esta carpeta."; return; }
    confirmar "¿Relanzar setup-env.sh para comprobar que es idempotente?" || return
    local log codigo
    log=$(mktemp)
    ./setup-env.sh >"$log" 2>&1; codigo=$?
    tail -n 15 "$log"
    TOTAL=$((TOTAL + 1)); SESION_TOTAL=$((SESION_TOTAL + 1))
    printf '\nCheckeando setup-env.sh se puede relanzar sin errores ...\n'
    if [ "$codigo" -eq 0 ]; then
        printf '%shealthy%s\n' "$VERDE" "$RESET"
    else
        printf '%sERROR: setup-env.sh terminó con código %d (log completo en %s)%s\n' "$ROJO" "$codigo" "$log" "$RESET"
        ERRORES=$((ERRORES + 1)); SESION_ERRORES=$((SESION_ERRORES + 1))
    fi
}

# ---------------------------------------------------------------------------
# Paso 11: reinicio automático
# ---------------------------------------------------------------------------
PASO_11="Reinicio tras una caída"
CHECKS_11=(
  "Política de reinicio de los tres contenedores|c11_1"
  "Contador de reinicios|c11_2"
  "* Simular una caída (kill -9)|c11_3"
)
c11_1() {
    prueba "política unless-stopped en servidor y clientes" "/$C: unless-stopped@@/$CI: unless-stopped@@/$CV: unless-stopped" \
        "docker inspect -f '{{.Name}}: {{.HostConfig.RestartPolicy.Name}}' \$C \$CI \$CV"
}
c11_2() { prueba "reinicios del servidor" 'reinicios: [0-9]+' "docker inspect -f 'reinicios: {{.RestartCount}}' \$C"; }
c11_3() {
    [ "$MODO_TODO" = 1 ] && { aviso "(simulación de caída omitida en el modo 'todo')"; return; }
    confirmar "¿Simular una caída? Mata el proceso del servidor con SIGKILL y espera a que Docker lo levante" || return
    local antes pid t=0 estado
    antes=$(docker inspect -f '{{.RestartCount}}' "$C")
    pid=$(docker inspect -f '{{.State.Pid}}' "$C")
    printf '$ kill -9 %s   (PID del proceso principal del servidor)\n' "$pid"
    kill -9 "$pid"
    while [ "$t" -lt 60 ]; do
        sleep 2; t=$((t + 2))
        estado=$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$C" 2>/dev/null)
        [ "$estado" = "running healthy" ] && break
    done
    prueba "el servidor vuelve a estar en marcha y sano sin intervención" 'running healthy' \
        "docker inspect -f '{{.State.Status}} {{.State.Health.Status}}' \$C"
    prueba "el contador de reinicios ha subido" "reinicios: $((antes + 1))\$" "docker inspect -f 'reinicios: {{.RestartCount}}' \$C"
    prueba "el log muestra la recuperación automática" 'not properly shut down@@redo starts@@ready to accept' \
        "grep -h -E 'not properly shut down|redo starts|ready to accept' pgdata/log/postgresql-*.log | tail -n 4"
    prueba "los clientes siguen en marcha" 'running' "docker inspect -f '{{.State.Status}}' \$CI \$CV"
}

# ---------------------------------------------------------------------------
# Ejecución y menús
# ---------------------------------------------------------------------------

NUM_PASOS=11

# ejecuta_check paso indice  (índice desde 1)
ejecuta_check() {
    local -n lista="CHECKS_$1"
    local entrada="${lista[$(($2 - 1))]}"
    [ -z "$entrada" ] && { aviso "No existe la comprobación $1.$2"; return; }
    "${entrada##*|}"
}

ejecuta_paso() {
    local -n lista="CHECKS_$1"
    local nombre="PASO_$1" i
    titulo "Paso $1: ${!nombre}"
    for i in $(seq 1 ${#lista[@]}); do ejecuta_check "$1" "$i"; done
}

lista_checks() {
    local -n lista="CHECKS_$1"
    local nombre="PASO_$1" i entrada
    printf '\n%sPaso %s: %s%s\n' "$NEGRITA" "$1" "${!nombre}" "$RESET"
    for i in $(seq 1 ${#lista[@]}); do
        entrada="${lista[$((i - 1))]}"
        printf '  %2d  %s\n' "$i" "${entrada%|*}"
    done
    printf '\n   t  Todas las comprobaciones de este paso\n   0  Volver\n'
}

submenu() {
    local n="$1" r
    local -n lista="CHECKS_$n"
    while true; do
        lista_checks "$n"
        read -rp $'\n¿Cuál? (número, varios separados por espacios, t = todas, 0 = volver): ' r || return
        set -- $r
        [ $# -eq 0 ] && continue
        case "$1" in
            0|q|Q) return ;;
            t|T)
                SESION_TOTAL=0; SESION_ERRORES=0
                ejecuta_paso "$n"; resumen_sesion ;;
            *)
                SESION_TOTAL=0; SESION_ERRORES=0
                titulo "Paso $n: $(eval echo "\$PASO_$n")"
                local x
                for x in "$@"; do
                    if [[ "$x" =~ ^[0-9]+$ ]] && [ "$x" -ge 1 ] && [ "$x" -le "${#lista[@]}" ]; then
                        ejecuta_check "$n" "$x"
                    else
                        aviso "Opción no válida: $x"
                    fi
                done
                resumen_sesion ;;
        esac
    done
}

menu_principal() {
    local i nombre
    printf '\n%sComprobaciones de la práctica 1 (ASGBD)%s\n' "$NEGRITA" "$RESET"
    for i in $(seq 1 $NUM_PASOS); do
        nombre="PASO_$i"
        printf '  %2d  %s\n' "$i" "${!nombre}"
    done
    printf '\n   t  Todos los pasos (sin las pruebas marcadas con *)\n   q  Salir\n'
}

# Modo no interactivo: ./comprobar.sh 3   ./comprobar.sh 3.2   ./comprobar.sh todo
if [ $# -gt 0 ]; then
    SESION_TOTAL=0; SESION_ERRORES=0
    for a in "$@"; do
        case "$a" in
            todo) MODO_TODO=1; for i in $(seq 1 $NUM_PASOS); do ejecuta_paso "$i"; done ;;
            *.*)  p=${a%%.*}; c=${a#*.}
                  if [[ "$p" =~ ^[0-9]+$ && "$c" =~ ^[0-9]+$ && "$p" -ge 1 && "$p" -le $NUM_PASOS ]]; then
                      titulo "Paso $p: $(eval echo "\$PASO_$p")"; ejecuta_check "$p" "$c"
                  else aviso "Opción no válida: $a"; fi ;;
            *)    if [[ "$a" =~ ^[0-9]+$ && "$a" -ge 1 && "$a" -le $NUM_PASOS ]]; then ejecuta_paso "$a"
                  else aviso "Opción no válida: $a"; fi ;;
        esac
    done
    resumen_sesion
    [ "$ERRORES" -eq 0 ]
    exit $?
fi

while true; do
    menu_principal
    read -rp $'\n¿Qué paso quieres comprobar? ' ELECCION || break
    case "$ELECCION" in
        q|Q) break ;;
        t|T|todo)
            MODO_TODO=1; SESION_TOTAL=0; SESION_ERRORES=0
            for i in $(seq 1 $NUM_PASOS); do ejecuta_paso "$i"; done
            resumen_sesion; MODO_TODO=0 ;;
        *)
            if [[ "$ELECCION" =~ ^[0-9]+$ ]] && [ "$ELECCION" -ge 1 ] && [ "$ELECCION" -le $NUM_PASOS ]; then
                submenu "$ELECCION"
            else
                aviso "Opción no válida: $ELECCION"
            fi ;;
    esac
done

printf '\n'
[ "$TOTAL" -gt 0 ] && printf 'Total de la sesión: %d comprobaciones, %d con error.\n' "$TOTAL" "$ERRORES"
[ "$ERRORES" -eq 0 ]
