#!/usr/bin/env bash
# Lleva la base a la versión del repositorio. Se puede ejecutar las veces que sea.
#
#   PSQL="<comando psql conectado a la base 'serving' como superusuario>" bash migrar.sh <dir-del-repo>
#
# En el servidor lo llama deploy-db.sh con PSQL="docker exec -i sfy-db psql -U postgres -d serving".
#
# Según el estado de la base:
#   vacía      -> crea todo con sql/01_esquema.sql y marca todas las migraciones como aplicadas
#   v1.0.0     -> (la base que tenía el backend) aplica todas las migraciones en orden
#   versionada -> aplica solo las migraciones que falten (tabla schema_migraciones)
# Siempre al final: sql/02_funciones_triggers.sql y sql/03_roles_permisos.sql (son repetibles)
# y, si viene APP_BACKEND_PASSWORD, fija la contraseña de app_backend.
#
# Antes de tocar una base con datos llama a $RESPALDO (si está definido).
set -euo pipefail

REPO="${1:?Uso: PSQL=... bash migrar.sh <dir-del-repo>}"
: "${PSQL:?Define PSQL con el comando psql de la base}"

q()      { $PSQL -v ON_ERROR_STOP=1 -X -q -At -c "$1"; }      # consulta de una línea
correr() { echo "   - $(basename "$1")"; $PSQL -v ON_ERROR_STOP=1 -X -q < "$1"; }
respaldar() { if [ -n "${RESPALDO:-}" ]; then echo ">> Respaldo previo"; $RESPALDO "$1"; fi; }

estado="$(q "SELECT CASE
    WHEN to_regclass('public.schema_migraciones') IS NOT NULL THEN 'versionada'
    WHEN to_regclass('public.pedidos') IS NOT NULL THEN 'v1.0.0'
    ELSE 'vacia' END")"
echo ">> Estado de la base: $estado"

TABLA="CREATE TABLE IF NOT EXISTS schema_migraciones (
    version  TEXT PRIMARY KEY,
    aplicada TIMESTAMPTZ NOT NULL DEFAULT now())"

marcar() { q "INSERT INTO schema_migraciones (version) VALUES ('$1') ON CONFLICT DO NOTHING"; }

mapfile -t MIGRACIONES < <(find "$REPO/migraciones" -maxdepth 1 -name '[0-9][0-9][0-9]_*.sql' | sort)

case "$estado" in
  vacia)
    echo ">> Base nueva: se crea el esquema completo"
    correr "$REPO/sql/01_esquema.sql"
    q "$TABLA"
    for m in "${MIGRACIONES[@]}"; do marcar "$(basename "$m" .sql)"; done   # ya incluidas en 01
    ;;
  v1.0.0)
    respaldar "antes-de-migrar"
    echo ">> Base 1.0.0: se aplican todas las migraciones"
    q "$TABLA"
    for m in "${MIGRACIONES[@]}"; do correr "$m"; marcar "$(basename "$m" .sql)"; done
    ;;
  versionada)
    pendientes=()
    for m in "${MIGRACIONES[@]}"; do
      v="$(basename "$m" .sql)"
      [ -n "$(q "SELECT 1 FROM schema_migraciones WHERE version = '$v'")" ] || pendientes+=("$m")
    done
    if [ "${#pendientes[@]}" -eq 0 ]; then
      echo ">> Sin migraciones pendientes"
    else
      respaldar "antes-de-migrar"
      echo ">> Migraciones pendientes: ${#pendientes[@]}"
      for m in "${pendientes[@]}"; do correr "$m"; marcar "$(basename "$m" .sql)"; done
    fi
    ;;
esac

echo ">> Funciones, triggers y permisos"
correr "$REPO/sql/02_funciones_triggers.sql"
correr "$REPO/sql/03_roles_permisos.sql"

if [ -n "${APP_BACKEND_PASSWORD:-}" ]; then
  # La contraseña es hexadecimal (openssl rand -hex): no lleva comillas ni caracteres especiales
  case "$APP_BACKEND_PASSWORD" in *[!A-Za-z0-9]*) echo "!! APP_BACKEND_PASSWORD debe ser alfanumérica" >&2; exit 1;; esac
  q "ALTER ROLE app_backend PASSWORD '$APP_BACKEND_PASSWORD'"
  echo ">> Contraseña de app_backend sincronizada con el .env"
fi

echo ">> Versión de la base: $(q "SELECT string_agg(version, ', ' ORDER BY version) FROM schema_migraciones")"
