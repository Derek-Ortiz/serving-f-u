# Serving for you · Base de datos

PostgreSQL 16 de la plataforma *Serving for you*. Este repositorio es dueño de la base: su estructura, sus
migraciones, sus respaldos y su despliegue. El backend
([Serving_for_you_Backend](https://github.com/pao243685/Serving_for_you_Backend)) solo se conecta a ella.

```
.
├── sql/
│   ├── 01_esquema.sql              # tablas, restricciones, índices y comentarios (versión actual completa)
│   ├── 02_funciones_triggers.sql   # bitácora, subtipos, vista v_pedidos, validaciones (repetible)
│   ├── 03_roles_permisos.sql       # usuario app_backend con permisos mínimos (repetible)
│   └── 04_pruebas.sql              # comprobaciones del esquema (no deja datos)
├── migraciones/
│   ├── 001_desde_1.0.0.sql         # de la base que tenía el backend a la versión actual
│   ├── 002_venta_sin_stock.sql     # el stock de un lote puede quedar en negativo
│   ├── 003_sin_canal_manual.sql    # canal solo EN_LINEA o MOSTRADOR
│   ├── 004_pedidos_subtipos.sql    # pedidos sin columnas opcionales (subtipos + bitácora)
│   └── 005_fechas_con_zona.sql     # todas las fechas como TIMESTAMPTZ
├── deploy/
│   ├── docker-compose.prod.yml     # contenedor sfy-db (se copia a /opt/sfy-db)
│   ├── deploy-db.sh                # lo ejecuta el pipeline en la EC2 del backend
│   ├── migrar.sh                   # aplica lo que falte según el estado de la base
│   └── backup.sh                   # respaldo completo a S3 (cron cada hora)
├── tests/squema-1.0.0.sql          # esquema anterior, solo para probar la migración en el CI
├── CAMBIOS.md                      # qué cambió respecto a la versión 1.0.0 y por qué
└── .github/workflows/ci-cd.yml
```

## Cómo se conecta el backend

Los dos corren en la **EC2 del backend**, cada uno con su propio `docker compose`, unidos por la red Docker
`sfy-red`:

```
EC2 backend
├── /opt/sfy-db   (este repo)   contenedor sfy-db (postgres:16) · sin puerto publicado · volumen de datos
└── /opt/sfy      (backend)     contenedor backend (FastAPI) → postgresql://app_backend@sfy-db:5432/serving
```

- Las contraseñas viven en `/opt/sfy/.env` de la instancia (`POSTGRES_PASSWORD`, `APP_BACKEND_PASSWORD`) y
  las usan los dos repositorios. Nunca están en Git.
- En cada despliegue se sincroniza la contraseña de `app_backend` con la del `.env`.
- Postgres no publica ningún puerto: solo lo alcanzan los contenedores de la red `sfy-red`.

## Pedidos: tabla base, subtipos y vista

`pedidos` guarda solo lo que todo pedido tiene; cada dato que depende del caso vive en su propia tabla, donde
es obligatorio:

| Tabla | Cuándo tiene fila | Qué guarda |
|---|---|---|
| `pedido_cliente` | Siempre en `EN_LINEA`; en `MOSTRADOR` si el comprador tiene cuenta | `cliente_id` |
| `pedido_sin_cuenta` | Solo `MOSTRADOR` sin cuenta | `nombre` (por defecto «Público general») |
| `pedido_entrega_domicilio` | Solo `tipo_entrega = DOMICILIO` | `direccion` |
| `pedido_programacion` | `EN_LINEA` desde `EN_PROCESO` | `fecha_estimada` |
| `pedido_cancelacion` | Solo `CANCELADO` | `cancelado_por`, `motivo` |
| `pedido_historial` | Cada cambio de estatus (trigger) | la fecha de cada etapa |

Las llaves compuestas impiden ligar un subtipo al caso equivocado y un trigger diferido revisa, al confirmar,
que no falte el que corresponde. **El backend lee y escribe en la vista `v_pedidos`**, que devuelve el pedido
en una fila (con la forma de antes) y reparte cada `INSERT`/`UPDATE` entre las tablas.

## Migraciones

`deploy/migrar.sh` revisa el estado de la base y hace solo lo necesario:

| Estado | Qué hace |
|---|---|
| Vacía | Crea todo con `sql/01_esquema.sql` y marca las migraciones como aplicadas. |
| Versión 1.0.0 (la del backend) | Respaldo y luego todas las migraciones en orden. |
| Versionada | Respaldo y luego solo las migraciones que falten (tabla `schema_migraciones`). |

Siempre al final vuelve a cargar `02` y `03` (son repetibles). Cada migración corre en una transacción: si
falla, el despliegue se detiene, la base queda como estaba y la migración no se marca.

**Para cambiar la base:** agrega `migraciones/005_descripcion.sql` con el cambio (dentro de
`BEGIN; … COMMIT;`) y actualiza también `sql/01_esquema.sql` para que una base nueva quede igual. El CI
comprueba los dos caminos.

## Despliegue

| Rama | Qué pasa en cada push |
|---|---|
| `develop` | Pruebas → despliegue automático (environment `develop`) |
| `main` | Pruebas → despliegue con aprobación (environment `production`) |
| Pull request | Solo pruebas |

El pipeline copia el repo a `/opt/sfy-db` en la EC2 del backend (con salto por la EC2 del front) y ejecuta
`deploy-db.sh`, que:

1. Crea la red `sfy-red` y el volumen si no existen.
2. **Primera vez:** si el Postgres que antes estaba dentro del backend sigue corriendo, lo respalda
   (`/opt/sfy-db/respaldos`) y lo detiene. El contenedor nuevo usa el **mismo volumen**, así que los datos se
   conservan.
3. Levanta `sfy-db`, espera a que esté listo y aplica las migraciones.
4. Programa el respaldo horario.

**Orden la primera vez:** primero este repositorio y después el backend. El backend se niega a desplegar si
`sfy-db` no está corriendo.

### Secretos de GitHub (Settings → Secrets and variables → Actions)

Los mismos valores que en el backend:

| Nombre | Valor |
|---|---|
| `EC2_SSH_KEY` | `labsuser.pem` completo |
| `EC2_FRONT_HOST` | IP elástica de la EC2 del front |
| `EC2_BACK_PRIVATE_IP` | IP privada de la EC2 del backend |

## Respaldos

`backup.sh` hace un respaldo **completo** (estructura y datos) cada hora, al minuto 15, y lo sube a
`s3://<S3_BUCKET>/backups/` con el rol de la instancia. También guarda los últimos 5 en `/opt/sfy-db/respaldos`.
Antes de cada migración se hace uno con la etiqueta `antes-de-migrar`.

```bash
bash /opt/sfy-db/backup.sh                 # respaldo manual
tail -20 /var/log/sfy-backup.log           # resultado de los automáticos
```

**Restaurar** un respaldo completo en una base vacía:

```bash
cd /opt/sfy-db
docker stop sfy-db && docker rm sfy-db
docker volume rm sfy-back_pgdata                       # ⚠️ borra la base actual
docker volume create sfy-back_pgdata
docker compose -p sfy-db --env-file /opt/sfy/.env -f docker-compose.yml up -d db
aws s3 cp s3://BUCKET/backups/ARCHIVO.sql.gz - | gunzip | docker exec -i sfy-db psql -U postgres -d serving
bash deploy-db.sh                                      # aplica lo que falte y sincroniza permisos
```

Los respaldos anteriores a este repositorio (hechos por el backend) son **solo de datos** de la versión 1.0.0:
para usarlos, carga primero `tests/squema-1.0.0.sql`, luego el respaldo, y después ejecuta `deploy-db.sh`.

## Probar en local

```bash
createdb serving
PSQL="psql -d serving" APP_BACKEND_PASSWORD=local123 bash deploy/migrar.sh .
psql -d serving -v ON_ERROR_STOP=1 -f sql/04_pruebas.sql      # "TODAS LAS PRUEBAS PASARON"
```
