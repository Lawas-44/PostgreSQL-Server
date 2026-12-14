# Imatge pròpia: l'oficial no inclou les extensions que necessita la pràctica.
# S'instal·len ara però no s'activen fins a la fase corresponent:
#   pgaudit  -> R3 (auditoria)
#   pg_cron  -> R8 (manteniment periòdic)
FROM postgres:16.4

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        postgresql-16-pgaudit \
        postgresql-16-cron \
 && rm -rf /var/lib/apt/lists/*
