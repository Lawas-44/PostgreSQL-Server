#!/usr/bin/env bash
# check-env.sh: comprueba que el servidor ha quedado bien montado tras setup-env.sh
# Uso (desde p1/):  sudo ./check-env.sh
# No modifica nada: solo consulta el catálogo y hace conexiones de prueba
# (las pruebas que podrían escribir se ejecutan dentro de una transacción con ROLLBACK).
# Las conexiones de prueba se hacen desde los dos clientes del docker-compose.yml.
cd "$(dirname "$0")" || exit 1

C=empresa-lcornejo-db
CLI_INT=empresa-lcornejo-client-interna
CLI_VIS=empresa-lcornejo-client-visitants
TS=/var/lib/postgresql/tablespaces

# Colores solo si la salida es un terminal
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    VERDE=$'\033[32m'; ROJO=$'\033[31m'; NEGRITA=$'\033[1m'; RESET=$'\033[0m'
else
    VERDE=""; ROJO=""; NEGRITA=""; RESET=""
fi

TOTAL=0
ERRORES=0
MSG=""

if ! docker info >/dev/null 2>&1; then
    printf '%sNo se puede usar Docker. Ejecuta el script con sudo: sudo ./check-env.sh%s\n' "$ROJO" "$RESET" >&2
    exit 1
fi

# Contraseñas de .env (solo se usan para las conexiones de prueba)
if [ -f .env ]; then
    set -a; source .env; set +a
fi

# ---------------------------------------------------------------------------
# Utilidades
# ---------------------------------------------------------------------------

# check "nombre" función: imprime "Checkeando nombre ... healthy" o el error en rojo
check() {
    local nombre="$1"
    shift
    TOTAL=$((TOTAL + 1))
    MSG=""
    printf 'Checkeando %s ... ' "$nombre"
    if "$@"; then
        printf '%shealthy%s\n' "$VERDE" "$RESET"
    else
        printf '%sERROR: %s%s\n' "$ROJO" "${MSG:-la comprobación ha fallado}" "$RESET"
        ERRORES=$((ERRORES + 1))
        return 1
    fi
}

# espera obtenido esperado descripción [pista]
espera() {
    [ "$1" = "$2" ] && return 0
    MSG="$3: se obtuvo '$1' y se esperaba '$2'${4:+ ($4)}"
    return 1
}

# sql "consulta" [base_de_datos]: ejecuta una consulta como postgres, sin cabeceras
sql() {
    docker exec "$C" psql -U postgres -d "${2:-postgres}" -tAc "$1" 2>/dev/null
}

primera_linea() { printf '%s' "${1%%$'\n'*}"; }

# consulta_como usuario contraseña "consulta": conexión real desde el cliente de la red interna
consulta_como() {
    docker exec -e PGPASSWORD="$2" "$CLI_INT" \
        psql -h "$C" -U "$1" -d empresa -tAc "$3" 2>&1
}

# La consulta tiene que funcionar
debe_funcionar() {  # usuario contraseña consulta descripción
    local out
    [ -n "$2" ] || { MSG="falta la contraseña de $1 en .env"; return 1; }
    out=$(consulta_como "$1" "$2" "$3") \
        || { MSG="$4 ha fallado: $(primera_linea "$out")"; return 1; }
}

# La consulta tiene que ser rechazada por falta de permisos
debe_fallar() {  # usuario contraseña consulta descripción
    local out
    [ -n "$2" ] || { MSG="falta la contraseña de $1 en .env"; return 1; }
    out=$(consulta_como "$1" "$2" "$3") \
        && { MSG="$4 debería estar prohibido y se ha permitido"; return 1; }
    case "$out" in
        *"permission denied"*) ;;
        *) MSG="$4 ha fallado, pero no por falta de permisos: $(primera_linea "$out")"; return 1 ;;
    esac
}

# Cuenta los rechazos de la red de visitantes que hay en el log del servidor
rechazos_en_log() {
    local n
    n=$(docker exec "$C" bash -c 'cat $PGDATA/log/postgresql-*.log 2>/dev/null | grep -c "rejects connection for host .172\.31\.0\."' 2>/dev/null || true)
    echo "${n:-0}"
}

resumen() {
    echo
    if [ "$ERRORES" -eq 0 ]; then
        printf '%s%sTodo correcto: %d/%d comprobaciones healthy%s\n' "$NEGRITA" "$VERDE" "$TOTAL" "$TOTAL" "$RESET"
        return 0
    fi
    printf '%s%s%d de %d comprobaciones han fallado%s\n' "$NEGRITA" "$ROJO" "$ERRORES" "$TOTAL" "$RESET"
    return 1
}

# ---------------------------------------------------------------------------
# Comprobaciones
# ---------------------------------------------------------------------------

c_env() {
    local v faltan=""
    [ -f .env ] || { MSG="no existe p1/.env (cópialo de .env.example y rellénalo)"; return 1; }
    for v in POSTGRES_PASSWORD ERP_PASSWORD PERSONAL_PASSWORD; do
        [ -n "${!v}" ] || faltan="$faltan $v"
    done
    [ -z "$faltan" ] || { MSG="faltan valores en .env:$faltan"; return 1; }
}

c_contenedor() {
    local estado
    estado=$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$C" 2>/dev/null) \
        || { MSG="el contenedor $C no existe (¿has ejecutado setup-env.sh?)"; return 1; }
    espera "$estado" "running healthy" "estado del contenedor"
}

c_puertos() {
    local p
    p=$(docker port "$C" 2>/dev/null)
    [ -z "$p" ] || { MSG="hay puertos publicados en el host: $(echo "$p" | tr '\n' ' ')"; return 1; }
}

c_mem_limit() {
    espera "$(docker inspect -f '{{.HostConfig.Memory}}' "$C")" 2147483648 \
        "límite de memoria del contenedor (bytes)" "falta mem_limit: 2g en docker-compose.yml"
}

c_restart() {
    espera "$(docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$C")" unless-stopped \
        "política de reinicio" "falta restart: unless-stopped en docker-compose.yml"
}

c_redes() {
    case " $REDES " in
        *"_interna=172.30.0."*) ;;
        *) MSG="el servidor no está en la red interna 172.30.0.0/24 (redes: $REDES)"; return 1 ;;
    esac
    case " $REDES " in
        *"_visitants=172.31.0."*) ;;
        *) MSG="el servidor no está en la red de visitantes 172.31.0.0/24 (redes: $REDES)"; return 1 ;;
    esac
}

c_volumenes() {
    local m
    for m in "bind:/var/lib/postgresql/data" "volume:$TS/erp" "volume:$TS/empleats"; do
        case " $MUNTATGES " in
            *" $m "*) ;;
            *) MSG="falta el montaje $m (montajes: $MUNTATGES)"; return 1 ;;
        esac
    done
}

c_ts_propietario() {
    local p
    p=$(docker exec "$C" stat -c '%U' "$TS/erp" "$TS/empleats" 2>/dev/null | tr '\n' ' ')
    espera "${p% }" "postgres postgres" "propietario de los directorios de los tablespaces"
}

c_tablespaces() {
    espera "$(sql "SELECT string_agg(spcname || '=' || pg_tablespace_location(oid), ',' ORDER BY spcname) FROM pg_tablespace WHERE spcname IN ('erp','empleats')")" \
        "empleats=$TS/empleats,erp=$TS/erp" "tablespaces erp y empleats"
}

c_hba() {
    local r errores total vis int
    r=$(sql "SELECT count(*) FILTER (WHERE error IS NOT NULL) || '|' || count(*)
                    || '|' || coalesce((SELECT min(line_number) FROM pg_hba_file_rules WHERE address = '172.31.0.0' AND auth_method = 'reject')::text, '-')
                    || '|' || coalesce((SELECT min(line_number) FROM pg_hba_file_rules WHERE address = '172.30.0.0' AND auth_method = 'scram-sha-256')::text, '-')
             FROM pg_hba_file_rules")
    [ -n "$r" ] || { MSG="no se ha podido consultar pg_hba_file_rules"; return 1; }
    IFS='|' read -r errores total vis int <<< "$r"
    [ "$errores" = 0 ] || { MSG="pg_hba.conf tiene $errores regla(s) con error"; return 1; }
    [ "$total" = 5 ] || { MSG="hay $total reglas cargadas y se esperaban 5"; return 1; }
    [ "$vis" != "-" ] || { MSG="falta la regla reject para 172.31.0.0/24"; return 1; }
    [ "$int" != "-" ] || { MSG="falta la regla scram-sha-256 para 172.30.0.0/24"; return 1; }
    [ "$vis" -lt "$int" ] || { MSG="la regla de visitantes (línea $vis) debe ir antes que la de la red interna (línea $int)"; return 1; }
}

c_max_conn() {
    espera "$(sql "SHOW max_connections")" 60 "max_connections"
}

c_memoria() {
    espera "$(sql "SHOW shared_buffers")" 512MB "shared_buffers" &&
    espera "$(sql "SHOW work_mem")" 6MB "work_mem" &&
    espera "$(sql "SHOW maintenance_work_mem")" 64MB "maintenance_work_mem"
}

c_sin_pendientes() {
    espera "$(sql "SELECT count(*) FROM pg_settings WHERE pending_restart")" 0 \
        "parámetros pendientes de reinicio" "reinicia el contenedor para aplicarlos"
}

c_log_config() {
    espera "$(sql "SHOW logging_collector")" on "logging_collector" &&
    espera "$(sql "SHOW log_connections")" on "log_connections"
}

c_log_fichero() {
    local f
    f=$(sql "SELECT coalesce(pg_current_logfile(), '')")
    [ -n "$f" ] || { MSG="el servidor no está escribiendo en ningún fichero de log"; return 1; }
    docker exec "$C" bash -c "test -s \"\$PGDATA/$f\"" 2>/dev/null \
        || { MSG="el fichero de log $f no existe o está vacío"; return 1; }
}

c_bd() {
    espera "$(sql "SELECT count(*) FROM pg_database WHERE datname = 'empresa'")" 1 "base de datos empresa" || return 1
    espera "$(sql "SELECT string_agg(nspname || '=' || pg_get_userbyid(nspowner), ',' ORDER BY nspname) FROM pg_namespace WHERE nspname IN ('erp','rrhh')" empresa)" \
        "erp=erp_owner,rrhh=rrhh_owner" "esquemas y propietarios"
}

c_tablas() {
    espera "$(sql "SELECT string_agg(tablename || ':' || tableowner || ':' || coalesce(tablespace, 'pg_default'), ',' ORDER BY tablename) FROM pg_tables WHERE schemaname IN ('erp','rrhh')" empresa)" \
        "comandes:erp_owner:erp,empleats:rrhh_owner:empleats,productes:erp_owner:erp" \
        "tablas, propietarios y tablespaces"
}

c_indices() {
    espera "$(sql "SELECT string_agg(indexname || ':' || coalesce(tablespace, 'pg_default'), ',' ORDER BY indexname) FROM pg_indexes WHERE schemaname IN ('erp','rrhh')" empresa)" \
        "comandes_pkey:erp,empleats_pkey:empleats,productes_pkey:erp" \
        "índices y tablespaces" "falta USING INDEX TABLESPACE en la clave primaria"
}

c_grupos_sin_login() {
    espera "$(sql "SELECT string_agg(rolname || ':' || rolcanlogin::text, ',' ORDER BY rolname) FROM pg_roles WHERE rolname IN ('erp_owner','rrhh_owner','rrhh_grup','analistes')")" \
        "analistes:false,erp_owner:false,rrhh_grup:false,rrhh_owner:false" \
        "propietarios y grupos sin LOGIN"
}

c_erp_cuenta() {
    local r
    r=$(sql "SELECT rolcanlogin::text || '|' || rolconnlimit || '|' || coalesce(rolvaliduntil::text, 'sin fecha') FROM pg_roles WHERE rolname = 'erp_app'")
    case "$r" in
        "true|45|infinity"|"true|45|sin fecha") ;;
        *) MSG="erp_app: se obtuvo '$r' y se esperaba 'LOGIN | 45 conexiones | sin caducidad'"; return 1 ;;
    esac
}

c_erp_permisos() {
    local ok="true" t p r
    for t in productes comandes; do
        for p in SELECT INSERT UPDATE DELETE; do
            ok="$ok AND has_table_privilege('erp_app','erp.$t','$p')"
        done
        ok="$ok AND has_sequence_privilege('erp_app','erp.${t}_id_seq','USAGE')"
    done
    r=$(sql "SELECT ($ok)::text || '|' || (NOT has_schema_privilege('erp_app','erp','CREATE')
                 AND NOT has_schema_privilege('erp_app','public','CREATE')
                 AND NOT has_schema_privilege('erp_app','rrhh','USAGE')
                 AND NOT has_table_privilege('erp_app','erp.productes','TRUNCATE'))::text" empresa)
    espera "$r" "true|true" "erp_app (SELECT/INSERT/UPDATE/DELETE | sin CREATE ni acceso a rrhh)"
}

c_personal_cuentas() {
    espera "$(sql "SELECT string_agg(rolname || ':' || rolcanlogin::text, ',' ORDER BY rolname) FROM pg_roles WHERE rolname IN ('rrhh1','rrhh2','analista1','analista2','analista3')")" \
        "analista1:true,analista2:true,analista3:true,rrhh1:true,rrhh2:true" "cuentas del personal con LOGIN"
}

c_personal_caducidad() {
    # Margen de 91 días para no fallar por diferencias de zona horaria el día del alta
    espera "$(sql "SELECT count(*) FROM pg_roles WHERE rolname IN ('rrhh1','rrhh2','analista1','analista2','analista3') AND rolvaliduntil > now() AND rolvaliduntil <= now() + interval '91 days'")" 5 \
        "cuentas con contraseña vigente y caducidad a 90 días como máximo" \
        "revisa VALID UNTIL: una contraseña caducada impide conectar"
}

c_pertenencia() {
    espera "$(sql "SELECT string_agg(g.rolname || '>' || m.rolname, ',' ORDER BY g.rolname, m.rolname) FROM pg_auth_members am JOIN pg_roles g ON am.roleid = g.oid JOIN pg_roles m ON am.member = m.oid WHERE g.rolname IN ('rrhh_grup','analistes')")" \
        "analistes>analista1,analistes>analista2,analistes>analista3,rrhh_grup>rrhh1,rrhh_grup>rrhh2" \
        "pertenencia a los grupos"
}

c_sin_admin() {
    espera "$(sql "SELECT count(*) FROM pg_roles WHERE rolname IN ('erp_owner','rrhh_owner','erp_app','rrhh_grup','analistes','rrhh1','rrhh2','analista1','analista2','analista3') AND (rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication)")" 0 \
        "cuentas con atributos de administración"
}

c_analistas_permisos() {
    local lectura="true" r p
    for t in productes comandes; do
        lectura="$lectura AND has_table_privilege('analista1','erp.$t','SELECT')"
    done
    for c in id nom cognoms departament; do
        lectura="$lectura AND has_column_privilege('analista1','rrhh.empleats','$c','SELECT')"
    done
    r=$(sql "SELECT ($lectura)::text || '|' || (NOT has_table_privilege('analista1','erp.productes','INSERT')
                 AND NOT has_table_privilege('analista1','erp.productes','UPDATE')
                 AND NOT has_table_privilege('analista1','erp.productes','DELETE')
                 AND NOT has_table_privilege('analista1','rrhh.empleats','UPDATE'))::text
              || '|' || (NOT has_column_privilege('analista1','rrhh.empleats','salari','SELECT'))::text" empresa)
    espera "$r" "true|true|true" "analistas (lectura | sin escritura | sin acceso al salario)"
}

c_rrhh_permisos() {
    espera "$(sql "SELECT (has_column_privilege('rrhh1','rrhh.empleats','salari','SELECT')
                  AND has_table_privilege('rrhh1','rrhh.empleats','INSERT')
                  AND has_table_privilege('rrhh1','rrhh.empleats','UPDATE')
                  AND has_table_privilege('rrhh1','rrhh.empleats','DELETE'))::text
              || '|' || (NOT has_schema_privilege('rrhh1','erp','USAGE'))::text" empresa)" \
        "true|true" "RRHH (gestiona empleados con salario | sin acceso al ERP)"
}

c_clientes() {
    local def nombre red prefijo ips
    for def in "$CLI_INT:_interna:172.30.0." "$CLI_VIS:_visitants:172.31.0."; do
        IFS=: read -r nombre red prefijo <<< "$def"
        espera "$(docker inspect -f '{{.State.Status}}' "$nombre" 2>/dev/null)" running \
            "estado del cliente $nombre" "¿has ejecutado docker compose up -d --wait?" || return 1
        ips=$(docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}}={{$v.IPAddress}} {{end}}' "$nombre")
        case " $ips " in
            *"$red=$prefijo"*) ;;
            *) MSG="$nombre debería estar en la red $red ($prefijo""0/24) y está en: $ips"; return 1 ;;
        esac
        [ "$(echo $ips | wc -w)" = 1 ] \
            || { MSG="$nombre debería estar en una sola red y está en: $ips"; return 1; }
    done
}

c_conexion_interna() {
    local ip
    [ -n "$POSTGRES_PASSWORD" ] || { MSG="falta POSTGRES_PASSWORD en .env"; return 1; }
    ip=$(docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" "$CLI_INT" \
        psql -h "$C" -U postgres -tAc "SELECT inet_client_addr()" 2>&1) \
        || { MSG="no conecta desde la red interna: $(primera_linea "$ip")"; return 1; }
    case "$ip" in
        172.30.0.*) ;;
        *) MSG="el servidor ve al cliente con una IP inesperada: $ip"; return 1 ;;
    esac
}

c_visitantes() {
    local out
    [ -n "$POSTGRES_PASSWORD" ] || { MSG="falta POSTGRES_PASSWORD en .env"; return 1; }
    RECHAZOS_ANTES=$(rechazos_en_log)
    out=$(docker exec -e PGPASSWORD="$POSTGRES_PASSWORD" "$CLI_VIS" \
        psql -h "$C" -U postgres -tAc "SELECT 1" 2>&1) \
        && { MSG="la red de visitantes ha podido conectar"; return 1; }
    case "$out" in
        *"pg_hba.conf rejects connection"*) ;;
        *) MSG="la conexión de visitantes falló, pero no por pg_hba.conf: $(primera_linea "$out")"; return 1 ;;
    esac
}

c_log_rechazo() {
    local ahora
    sleep 1
    ahora=$(rechazos_en_log)
    [ "$ahora" -gt "${RECHAZOS_ANTES:-0}" ] \
        || { MSG="el intento rechazado de visitantes no aparece en el log del servidor"; return 1; }
}

c_erp_conecta() {
    debe_funcionar erp_app "$ERP_PASSWORD" "SELECT count(*) FROM erp.productes" "la lectura de erp.productes"
}

c_erp_no_crea() {
    # Dentro de una transacción con ROLLBACK: si se permitiera, no queda nada creado
    debe_fallar erp_app "$ERP_PASSWORD" "BEGIN; CREATE TABLE erp.check_tmp (id integer); ROLLBACK;" "crear tablas con erp_app"
}

c_erp_no_rrhh() {
    debe_fallar erp_app "$ERP_PASSWORD" "SELECT count(*) FROM rrhh.empleats" "leer empleados con erp_app"
}

c_analista_lee() {
    debe_funcionar analista1 "$PERSONAL_PASSWORD" "SELECT id, nom, cognoms, departament FROM rrhh.empleats" "la lectura de empleados" &&
    debe_funcionar analista1 "$PERSONAL_PASSWORD" "SELECT count(*) FROM erp.productes" "la lectura del ERP"
}

c_analista_sin_salario() {
    debe_fallar analista1 "$PERSONAL_PASSWORD" "SELECT salari FROM rrhh.empleats" "leer el salario con un analista" &&
    debe_fallar analista1 "$PERSONAL_PASSWORD" "SELECT * FROM rrhh.empleats" "SELECT * sobre empleados con un analista"
}

c_analista_solo_lectura() {
    # WHERE false: aunque se permitiera, no modificaría ninguna fila
    debe_fallar analista1 "$PERSONAL_PASSWORD" "UPDATE erp.productes SET stock = stock WHERE false" "modificar el ERP con un analista"
}

c_rrhh_salario() {
    debe_funcionar rrhh1 "$PERSONAL_PASSWORD" "SELECT nom, salari FROM rrhh.empleats" "la lectura de salarios por RRHH"
}

c_rrhh_no_erp() {
    debe_fallar rrhh1 "$PERSONAL_PASSWORD" "SELECT count(*) FROM erp.productes" "leer el ERP con RRHH"
}

# ---------------------------------------------------------------------------
# Ejecución
# ---------------------------------------------------------------------------

printf '%sComprobando el servidor %s%s\n\n' "$NEGRITA" "$C" "$RESET"

check "ficheros de configuración (.env con las tres contraseñas)" c_env
check "contenedor $C (en marcha y healthy)" c_contenedor || { resumen; exit 1; }

# Datos del contenedor que usan las comprobaciones siguientes
REDES=$(docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}}={{$v.IPAddress}} {{end}}' "$C")
MUNTATGES=$(docker inspect -f '{{range .Mounts}}{{.Type}}:{{.Destination}} {{end}}' "$C")

check "puertos (ninguno publicado en el host)" c_puertos
check "límite de memoria del contenedor (2 GiB)" c_mem_limit
check "política de reinicio (unless-stopped)" c_restart
check "redes (interna 172.30.0.0/24 y visitantes 172.31.0.0/24)" c_redes
check "volúmenes (datos, tablespace erp y tablespace empleats)" c_volumenes
check "propietario de los directorios de los tablespaces" c_ts_propietario
check "tablespaces erp y empleats" c_tablespaces
check "reglas de acceso (pg_hba.conf)" c_hba
check "conexiones máximas (max_connections = 60)" c_max_conn
check "memoria (shared_buffers, work_mem y maintenance_work_mem)" c_memoria
check "parámetros pendientes de reinicio" c_sin_pendientes
check "registro del servidor en fichero (logging_collector y log_connections)" c_log_config
check "fichero de log persistente" c_log_fichero
check "base de datos empresa y esquemas" c_bd
check "tablas, propietarios y tablespaces" c_tablas
check "índices en los tablespaces de sus tablas" c_indices
check "propietarios y grupos sin inicio de sesión" c_grupos_sin_login
check "cuenta del ERP (erp_app, 45 conexiones, sin caducidad)" c_erp_cuenta
check "privilegios de erp_app" c_erp_permisos
check "cuentas del personal" c_personal_cuentas
check "caducidad de las contraseñas del personal (90 días)" c_personal_caducidad
check "pertenencia a los grupos rrhh_grup y analistes" c_pertenencia
check "cuentas sin atributos de administración" c_sin_admin
check "privilegios de los analistas" c_analistas_permisos
check "privilegios de RRHH" c_rrhh_permisos
check "clientes (uno en la red interna y otro en la de visitantes)" c_clientes
check "acceso desde el cliente de la red interna" c_conexion_interna
check "rechazo del cliente de la red de visitantes" c_visitantes
check "rechazo registrado en el log del servidor" c_log_rechazo
check "conexión del ERP con su contraseña" c_erp_conecta
check "erp_app no puede crear tablas" c_erp_no_crea
check "erp_app sin acceso a los datos de empleados" c_erp_no_rrhh
check "analistas: lectura de empleados y del ERP" c_analista_lee
check "analistas: salario oculto" c_analista_sin_salario
check "analistas: solo lectura" c_analista_solo_lectura
check "RRHH: lectura de salarios" c_rrhh_salario
check "RRHH: sin acceso al ERP" c_rrhh_no_erp

resumen
exit $?