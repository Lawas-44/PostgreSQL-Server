# Seguridad, automatización y recuperación del servidor PostgreSQL

Documentación del trabajo realizado sobre el servidor de base de datos de la empresa: cifrado de conexiones y datos sensibles, auditoría, copias de seguridad, recuperación ante desastres y automatización de reglas y tareas.

| | |
|---|---|
| **SGBD** | PostgreSQL 16.4 (imagen propia basada en `postgres:16.4`) |
| **Plataforma** | Docker Compose |
| **Módulo** | ASGBD · Práctica 2 |
| **Responsable** | Luis Cornejo |

## Contenido

1. [Resumen](#1-resumen)
2. [Arquitectura](#2-arquitectura)
3. [Estructura del repositorio](#3-estructura-del-repositorio)
4. [Despliegue](#4-despliegue)
5. [Requisitos](#5-requisitos)
   - [R1. Conexiones cifradas](#r1-conexiones-cifradas)
   - [R2. Datos sensibles](#r2-datos-sensibles)
   - [R3. Auditoría](#r3-auditoría)
   - [R4. Copia lógica automatizada](#r4-copia-lógica-automatizada)
   - [R5. Recuperación ante un desastre](#r5-recuperación-ante-un-desastre)
   - [R6. Registro de pedidos](#r6-registro-de-pedidos)
   - [R7. Integridad e historial](#r7-integridad-e-historial)
   - [R8. Mantenimiento automatizado](#r8-mantenimiento-automatizado)
   - [R9. Ampliación: volver atrás en el tiempo](#r9-ampliación-volver-atrás-en-el-tiempo)
   - [R10. Ampliación: catálogo de copias](#r10-ampliación-catálogo-de-copias)
6. [Alcance y limitaciones](#6-alcance-y-limitaciones)
7. [Control de versiones y entrega](#7-control-de-versiones-y-entrega)

---

## 1. Resumen

| Requisito | Cómo se ha resuelto | Evidencia |
|---|---|---|
| **R1** Conexiones cifradas | *Pendiente* | [R1](#r1-conexiones-cifradas) |
| **R2** Datos sensibles | *Pendiente* | [R2](#r2-datos-sensibles) |
| **R3** Auditoría | *Pendiente* | [R3](#r3-auditoría) |
| **R4** Copia lógica automatizada | *Pendiente* | [R4](#r4-copia-lógica-automatizada) |
| **R5** Recuperación ante un desastre | *Pendiente* | [R5](#r5-recuperación-ante-un-desastre) |
| **R6** Registro de pedidos | *Pendiente* | [R6](#r6-registro-de-pedidos) |
| **R7** Integridad e historial | *Pendiente* | [R7](#r7-integridad-e-historial) |
| **R8** Mantenimiento automatizado | *Pendiente* | [R8](#r8-mantenimiento-automatizado) |
| **R9** Volver atrás en el tiempo *(opcional)* | *Pendiente* | [R9](#r9-ampliación-volver-atrás-en-el-tiempo) |
| **R10** Catálogo de copias *(opcional)* | *Pendiente* | [R10](#r10-ampliación-catálogo-de-copias) |

---

## 2. Arquitectura

```
                  ┌──────────────────────────────────────┐
                  │              empresa-db              │
  empresa-client  │   PostgreSQL 16.4 (imagen propia)    │
  (ERP / RRHH) ──►│                                      │
                  │   empresa                            │
                  │    ├── erp   productes, comandes     │
                  │    └── rrhh  empleats                │
                  └──────────────────┬───────────────────┘
                                     │
                              volumen pgdata
```

*Se ampliará con el cifrado (R1) y los volúmenes de copias (R4, R5).*

### Modelo de datos y cuentas

| Esquema | Propietario | Tabla | Contenido |
|---|---|---|---|
| `erp` | `erp` (NOLOGIN) | `productes` | Nombre, precio y stock |
| `erp` | `erp` (NOLOGIN) | `comandes` | Producto, cantidad, estado (`pendent`, `enviada`, `anul·lada`) y fecha |
| `rrhh` | `rrhh` (NOLOGIN) | `empleats` | Nombre y salario |

| Cuenta | Quién es | Privilegios iniciales |
|---|---|---|
| `erp_app` | Aplicación ERP | `SELECT` en `productes`; `SELECT, INSERT, UPDATE` en `comandes` |
| `laura` | Personal de RRHH (miembro de `g_rrhh`) | `SELECT, INSERT, UPDATE, DELETE` en `empleats` |

---

## 3. Estructura del repositorio

```
p2/
├── README.md
├── Dockerfile             Imagen propia: postgres:16.4 + pgaudit + pg_cron
├── docker-compose.yml     Servidor, cliente, red y volúmenes
├── setup-env.sh           Montaje completo e idempotente del escenario
├── .env.example           Plantilla de contraseñas (sin secretos)
├── conf/                  Ficheros de configuración
├── sql/
│   ├── 00_base.sql        Datos iniciales del enunciado (sin modificar)
│   └── 01_contrasenyes.sql  Sustituye las contraseñas de ejemplo por las de .env
├── scripts/               Copias de seguridad y mantenimiento
└── img/                   Capturas
```

No se versionan (ver `.gitignore` en la raíz): `.env`, claves privadas, claves de cifrado ni copias de seguridad.

---

## 4. Despliegue

### Requisitos previos

- Docker Engine con el plugin Docker Compose v2
- Git
- Acceso a Internet para construir la imagen (paquetes de `apt.postgresql.org`)

### Procedimiento

```bash
git clone <URL-del-repositorio>
cd CornejoLuis-ASGBD/p2

cp .env.example .env
nano .env                    # definir las tres contraseñas

./setup-env.sh
```

### Variables de entorno

| Variable | Uso |
|---|---|
| `POSTGRES_PASSWORD` | Superusuario `postgres` (solo se aplica al inicializar el volumen) |
| `ERP_PASSWORD` | Cuenta `erp_app` |
| `LAURA_PASSWORD` | Cuenta `laura` |

### Qué hace `setup-env.sh`

El script es **idempotente**: se puede ejecutar varias veces sin duplicar objetos.

1. Comprueba que existe `.env` y carga las contraseñas.
2. Construye la imagen, arranca los contenedores y espera a que el servidor esté `healthy`.
3. Ejecuta `00_base.sql` solo si los datos iniciales no existen todavía.
4. Sustituye las contraseñas de ejemplo (`'exemple'`) por las de `.env`. Se aplica siempre, así un cambio en `.env` se refleja en el servidor.

#### Decisiones

- **Imagen propia (`Dockerfile`)**: la imagen oficial no incluye `pgaudit` ni `pg_cron`. Se instalan desde el repositorio oficial de PostgreSQL (`apt.postgresql.org`, ya configurado en la imagen) y se activan en sus requisitos.
- **`POSTGRES_DB=empresa`**: el script del enunciado da por hecho que la base de datos `empresa` existe; la crea el propio contenedor en la primera inicialización.
- **Script del enunciado intacto**: `00_base.sql` no se modifica; las contraseñas reales se aplican después (`01_contrasenyes.sql`) mediante variables de `psql`, para que no queden escritas en ningún fichero del repositorio.
- **Volumen con nombre (`pgdata`)** en lugar de un directorio del host: evita depender de `sudo` para los permisos y permite vaciarlo de forma controlada en la prueba de desastre (R5).
- **Sin puertos publicados**: solo se accede desde la red de Docker (contenedor `empresa-client`), igual que en la P1.

#### Verificación

```
$ docker exec empresa-db psql -U postgres -d empresa -c "\du"
                             List of roles
 Role name |                         Attributes
-----------+------------------------------------------------------------
 erp       | Cannot login
 erp_app   |
 g_rrhh    | Cannot login
 laura     |
 postgres  | Superuser, Create role, Create DB, Replication, Bypass RLS
 rrhh      | Cannot login

$ docker exec -e PGPASSWORD=*** empresa-client psql -U laura -c "SELECT current_user, * FROM rrhh.empleats"
 current_user | id |    nom    |  salari
--------------+----+-----------+----------
 laura        |  1 | Empleat 1 | 24000.00
 laura        |  2 | Empleat 2 | 31000.00
```

---

## 5. Requisitos

### R1. Conexiones cifradas

*Pendiente.*

### R2. Datos sensibles

*Pendiente.*

### R3. Auditoría

*Pendiente.*

### R4. Copia lógica automatizada

*Pendiente.*

### R5. Recuperación ante un desastre

*Pendiente.*

### R6. Registro de pedidos

*Pendiente.*

### R7. Integridad e historial

*Pendiente.*

### R8. Mantenimiento automatizado

*Pendiente.*

### R9. Ampliación: volver atrás en el tiempo

*Pendiente.*

### R10. Ampliación: catálogo de copias

*Pendiente.*

---

## 6. Alcance y limitaciones

*Pendiente.*

---

## 7. Control de versiones y entrega

La versión entregada se marca con la etiqueta `P2`:

```bash
git tag P2
git push --tags
```
