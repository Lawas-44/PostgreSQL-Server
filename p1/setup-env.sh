#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

### COMPROVACIO DE SECRETS
# El fitxer .env no es puja al repositori: cal crear-lo a partir de .env.example
if [ ! -f .env ]; then
    echo "Falta p1/.env. Copia .env.example a .env i posa-hi la contrasenya." >&2
    exit 1
fi

### CONTENIDORS
# Crea/arranca els contenidors si cal i espera que estiguen sans (healthy)
docker compose up -d --wait

### PERMISOS DELS TABLESPACES
# Els volums nous es creen com a root; PostgreSQL necessita que els
# directoris dels tablespaces pertanyen a l'usuari postgres
docker exec -u root empresa-lcornejo-db chown postgres:postgres \
    /var/lib/postgresql/tablespaces/erp \
    /var/lib/postgresql/tablespaces/empleats

### CONFIGURACIO D'ACCES (pg_hba.conf)
docker cp conf/pg_hba.conf empresa-lcornejo-db:/var/lib/postgresql/data/pg_hba.conf
docker exec -u root empresa-lcornejo-db chown postgres:postgres /var/lib/postgresql/data/pg_hba.conf
docker exec empresa-lcornejo-db psql -U postgres -c "SELECT pg_reload_conf();"

### TABLESPACES
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SELECT 1 FROM pg_tablespace WHERE spcname='erp'")" != "1" ]; then
    docker exec -i empresa-lcornejo-db psql -U postgres < sql/01_tablespaces.sql
fi

### REGISTRE DEL SERVIDOR
# logging_collector es estatic: cal reiniciar perque s'aplique
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SHOW logging_collector")" != "on" ]; then
    docker exec -i empresa-lcornejo-db psql -U postgres < sql/02_logging.sql
    docker restart empresa-lcornejo-db
    docker compose up -d --wait
fi

### CONNEXIONS
# max_connections es estatic: cal reiniciar perque s'aplique
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SHOW max_connections")" != "60" ]; then
    docker exec -i empresa-lcornejo-db psql -U postgres < sql/03_connexions.sql
    docker restart empresa-lcornejo-db
    docker compose up -d --wait
fi

### MEMORIA
# shared_buffers es estatic: cal reiniciar perque s'aplique
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SHOW shared_buffers")" != "512MB" ]; then
    docker exec -i empresa-lcornejo-db psql -U postgres < sql/04_memoria.sql
    docker restart empresa-lcornejo-db
    docker compose up -d --wait
fi

### ESTRUCTURA I COMPTE DE L'ERP
# Les contrasenyes venen de .env, no dels fitxers SQL
set -a; source .env; set +a
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SELECT 1 FROM pg_database WHERE datname='empresa'")" != "1" ]; then
    docker exec -i empresa-lcornejo-db psql -U postgres < sql/05_estructura.sql
fi
if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SELECT 1 FROM pg_roles WHERE rolname='erp_app'")" != "1" ]; then
    docker exec -i empresa-lcornejo-db psql -U postgres -v erp_password="$ERP_PASSWORD" < sql/06_compte_erp.sql
fi

if [ "$(docker exec empresa-lcornejo-db psql -U postgres -tAc "SELECT 1 FROM pg_roles WHERE rolname='rrhh_grup'")" != "1" ]; then
    CADUCA=$(date -d '+90 days' +%F)
    docker exec -i empresa-lcornejo-db psql -U postgres \
        -v personal_password="$PERSONAL_PASSWORD" -v caduca="$CADUCA" < sql/07_personal.sql
fi