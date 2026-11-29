#!/usr/bin/env bash
# Despliega la base en la EC2 del backend. Lo ejecuta GitHub Actions por SSH:
#   bash /opt/sfy-db/deploy-db.sh
# 1. Crea la red sfy-red y el volumen si no existen.
# 2. Si el Postgres viejo del backend sigue corriendo, lo respalda y lo detiene
#    (dos Postgres sobre el mismo volumen lo corromperían).
# 3. Levanta sfy-db, espera a que esté listo y aplica las migraciones pendientes.
# 4. Programa el respaldo horario a S3.
set -euo pipefail
cd /opt/sfy-db

ENV_FILE=/opt/sfy/.env
[ -f "$ENV_FILE" ] || { echo "!! Falta $ENV_FILE (lo crea la instancia al arrancar)" >&2; exit 1; }
get_env() { grep -E "^$1=" "$ENV_FILE" | head -n1 | cut -d= -f2- || true; }
VOLUMEN="$(get_env PGDATA_VOLUME)"; VOLUMEN="${VOLUMEN:-sfy-back_pgdata}"

dc() { PGDATA_VOLUME="$VOLUMEN" docker compose -p sfy-db --env-file "$ENV_FILE" -f docker-compose.yml "$@"; }

docker network inspect sfy-red >/dev/null 2>&1 || docker network create sfy-red >/dev/null
docker volume inspect "$VOLUMEN" >/dev/null 2>&1 || docker volume create "$VOLUMEN" >/dev/null

# --- Transición desde la versión anterior (Postgres dentro del compose del backend)
VIEJO="$(docker ps -q --filter label=com.docker.compose.project=sfy-back \
                      --filter label=com.docker.compose.service=db)"
if [ -n "$VIEJO" ]; then
  echo ">> El Postgres del backend sigue activo: respaldo completo y se detiene"
  mkdir -p respaldos
  F="respaldos/serving_$(date -u +%Y%m%dT%H%M%SZ)_antes-de-separar.sql.gz"
  docker exec "$VIEJO" pg_dump -U postgres -d serving | gzip > "$F"
  echo "   respaldo local: /opt/sfy-db/$F"
  docker stop "$VIEJO" >/dev/null && docker rm "$VIEJO" >/dev/null
fi

echo ">> Levantando sfy-db"
dc up -d --remove-orphans db
for _ in $(seq 1 60); do
  [ "$(docker inspect -f '{{.State.Health.Status}}' sfy-db 2>/dev/null)" = healthy ] && break
  sleep 2
done
[ "$(docker inspect -f '{{.State.Health.Status}}' sfy-db)" = healthy ] \
  || { dc logs --tail=40 db >&2; echo "!! sfy-db no quedó lista" >&2; exit 1; }

# Mientras el backend no se vuelva a desplegar, sigue buscando la base como "db" en su red:
# se conecta también ahí para que no haya corte.
if docker network inspect sfy-back_default >/dev/null 2>&1; then
  docker network connect --alias db sfy-back_default sfy-db 2>/dev/null || true
fi

echo ">> Migraciones"
PSQL="docker exec -i sfy-db psql -U postgres -d serving" \
RESPALDO="bash /opt/sfy-db/backup.sh" \
APP_BACKEND_PASSWORD="$(get_env APP_BACKEND_PASSWORD)" \
  bash migrar.sh /opt/sfy-db

# --- Respaldo cada hora (minuto 15) con este repositorio
sudo touch /var/log/sfy-backup.log && sudo chown ubuntu:ubuntu /var/log/sfy-backup.log
printf '%s\n' \
  'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/snap/bin' \
  '15 * * * * ubuntu bash /opt/sfy-db/backup.sh >> /var/log/sfy-backup.log 2>&1' \
  | sudo tee /etc/cron.d/sfy-backup >/dev/null
sudo chmod 644 /etc/cron.d/sfy-backup

echo ">> OK: base lista en sfy-db:5432 (red sfy-red)"
