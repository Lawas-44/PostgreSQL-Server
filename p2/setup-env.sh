#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

DB=empresa-db
psql_db() { docker exec -i "$DB" psql -U postgres -v ON_ERROR_STOP=1 -d empresa "$@"; }

### SECRETS
if [ ! -f .env ]; then
    echo "Falta p2/.env. Copia .env.example a .env i posa-hi les contrasenyes." >&2
    exit 1
fi
set -a; source .env; set +a

### CONTENIDORS
docker compose up -d --build --wait

### DADES INICIALS (nomes la primera vegada)
if [ "$(psql_db -tAc "SELECT 1 FROM pg_roles WHERE rolname='erp_app'")" != "1" ]; then
    psql_db < sql/00_base.sql
fi

### CONTRASENYES REALS (s'aplica sempre: si canvia .env, s'actualitza)
psql_db -v erp_password="$ERP_PASSWORD" -v laura_password="$LAURA_PASSWORD" \
    < sql/01_contrasenyes.sql
