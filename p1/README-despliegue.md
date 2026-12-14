## Clonado y despliegue

### Requisitos

- Git
- Docker con el plugin Compose (`docker compose`)
- Permisos de `sudo` (el script cambia propietarios dentro de los volúmenes y lee `pgdata/`)

### 1. Clonar el repositorio

```bash
git clone git@github.com:fpmislata-asix2-asgbd/LuisCornejo-ASGBD.git
cd LuisCornejo-ASGBD
git checkout P1        # etiqueta de la entrega
cd p1
```

Si no tienes clave SSH configurada en GitHub, usa la URL HTTPS:
`https://github.com/fpmislata-asix2-asgbd/LuisCornejo-ASGBD.git`

### 2. Crear el fichero de contraseñas

`.env` no está en el repositorio (contiene las contraseñas). Se crea a partir de la plantilla:

```bash
cp .env.example .env
nano .env
```

Rellena los tres valores con las contraseñas que quieras:

```
POSTGRES_PASSWORD=<contraseña del administrador postgres>
ERP_PASSWORD=<contraseña de la cuenta erp_app>
PERSONAL_PASSWORD=<contraseña inicial del personal>
```

### 3. Desplegar

```bash
sudo ./setup-env.sh
```

El script levanta el servidor y los dos clientes (uno por red) y aplica toda la configuración: reglas de acceso, tablespaces, log, conexiones, memoria, estructura y cuentas. Se puede volver a ejecutar sin romper nada.

### 4. Comprobar

```bash
sudo ./check-env.sh      # resumen automático: healthy / ERROR
sudo ./comprobar.sh      # menú para comprobar paso a paso
```

### 5. Uso básico

```bash
# Administrar desde dentro del servidor
docker exec -it empresa-lcornejo-db psql -U postgres

# Conectar desde la red interna (permitida)
set -a; source .env; set +a
docker exec -it -e PGPASSWORD="$PERSONAL_PASSWORD" empresa-lcornejo-client-interna \
  psql -h empresa-lcornejo-db -U analista1

# Conectar desde la red de visitantes (rechazada por pg_hba.conf)
docker exec -it -e PGPASSWORD="$POSTGRES_PASSWORD" empresa-lcornejo-client-visitants \
  psql -h empresa-lcornejo-db -U postgres
```

### 6. Parar y borrar

```bash
docker compose down              # elimina los contenedores y conserva los datos
docker compose down --volumes    # elimina también los volúmenes de los tablespaces
sudo rm -rf pgdata               # elimina el directorio de datos (borra la base de datos)
```

> **Aviso.** `POSTGRES_PASSWORD` solo se aplica la primera vez que se crea `pgdata`. Si cambias el `.env` después, hay que borrar `pgdata` o cambiar la contraseña con `ALTER ROLE`.
