# Laboratorio ASGBD · Administración de PostgreSQL

Repositorio de las prácticas de Administración de Sistemas Gestores de Bases de Datos (ASIX2).

- **P1** (`p1/`): servidor PostgreSQL 16 desplegado con Docker Compose para una empresa con ERP y Recursos Humanos.
- Se configuraron tablespaces separados, registro de conexiones, límites de conexiones y memoria, y dos redes (interna permitida, visitantes rechazada) controladas con `pg_hba.conf`.
- Se creó la base de datos `empresa` con los esquemas `erp` y `rrhh`, y roles con privilegios mínimos (los analistas no ven el salario).
- Todo se despliega con `setup-env.sh` y se verifica con `check-env.sh` y `test-cli.sh`.
- Documentación: `p1/README.md` (completa) y `p1/README-despliegue.md` (guía rápida de despliegue).
