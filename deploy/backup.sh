#!/usr/bin/env bash
# Respaldo COMPLETO de la base (estructura + datos) a S3 con el rol de la instancia (sin claves).
#   bash /opt/sfy-db/backup.sh [etiqueta]      # el cron lo corre cada hora sin etiqueta
# Guarda también una copia local en /opt/sfy-db/respaldos (las últimas 5).
set -euo pipefail
export PATH="$PATH:/snap/bin"   # cron no incluye /snap/bin, donde está la AWS CLI
cd /opt/sfy-db

ETIQUETA="${1:-}"
BUCKET="$(grep -E '^S3_BUCKET=' /opt/sfy/.env | head -n1 | cut -d= -f2- || true)"
FILE="serving_$(date -u +%Y%m%dT%H%M%SZ)${ETIQUETA:+_$ETIQUETA}.sql.gz"

mkdir -p respaldos
docker exec sfy-db pg_dump -U postgres -d serving | gzip > "respaldos/$FILE"
find respaldos -name '*.sql.gz' -printf '%T@ %p\n' | sort -rn | tail -n +6 | cut -d' ' -f2- | xargs -r rm -f
echo "Respaldo local: /opt/sfy-db/respaldos/$FILE"

if [ -n "$BUCKET" ]; then
  aws s3 cp --only-show-errors "respaldos/$FILE" "s3://${BUCKET}/backups/${FILE}"
  echo "Respaldo subido: s3://${BUCKET}/backups/${FILE}"
else
  echo "S3_BUCKET vacío en /opt/sfy/.env: solo queda la copia local"
fi
