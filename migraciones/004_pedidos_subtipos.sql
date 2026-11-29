-- =====================================================================
-- 004 · Pedidos sin columnas opcionales (fechas desde la bitácora + subtipos)
--
-- Lo que dependía del caso sale de pedidos y pasa a tablas 1 a 1 con columnas obligatorias:
--   cliente_id / nombre_comprador        -> pedido_cliente / pedido_sin_cuenta
--   direccion_entrega                    -> pedido_entrega_domicilio (solo DOMICILIO)
--   fecha_entrega_estimada               -> pedido_programacion (solo EN_LINEA)
--   cancelado_por / motivo_cancelacion   -> pedido_cancelacion (solo CANCELADO)
--   fecha_por_validar ... fecha_cancelacion -> pedido_historial (ya las tenía; se completa)
-- La vista v_pedidos (sql/02) devuelve el pedido con la forma de antes y admite escrituras.
-- Conserva todos los datos. Una sola transacción: si algo falla, la base queda como estaba.
-- =====================================================================
BEGIN;

-- 1. El trigger que llenaba las columnas de fecha ya no aplica
DROP TRIGGER IF EXISTS trg_pedidos_fechas_etapa ON pedidos;
DROP FUNCTION IF EXISTS tg_pedidos_fechas_etapa();

-- 2. La bitácora pasa a ser la fuente de las fechas: se agrega lo que le falte
INSERT INTO pedido_historial (pedido_id, estatus_anterior, estatus_nuevo, fecha)
SELECT p.id_pedido, NULL, e.estatus, e.fecha
FROM pedidos p
CROSS JOIN LATERAL (VALUES ('POR_VALIDAR', p.fecha_por_validar), ('EN_PROCESO', p.fecha_en_proceso),
                           ('EN_ENVIO', p.fecha_en_envio), ('ENTREGADO', p.fecha_entrega_real),
                           ('CANCELADO', p.fecha_cancelacion)) AS e(estatus, fecha)
WHERE e.fecha IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM pedido_historial h
                  WHERE h.pedido_id = p.id_pedido AND h.estatus_nuevo = e.estatus);

-- 3. Una venta de mostrador siempre se entrega en el local
UPDATE pedidos SET tipo_entrega = 'EN_LOCAL' WHERE canal = 'MOSTRADOR' AND tipo_entrega <> 'EN_LOCAL';

-- 4. Llaves de destino para los subtipos
ALTER TABLE pedidos
    ADD CONSTRAINT pedidos_id_canal_key   UNIQUE (id_pedido, canal),
    ADD CONSTRAINT pedidos_id_entrega_key UNIQUE (id_pedido, tipo_entrega),
    ADD CONSTRAINT pedidos_id_estatus_key UNIQUE (id_pedido, estatus);

-- 5. Subtipos (mismas definiciones que sql/01_esquema.sql)
CREATE TABLE pedido_cliente (
    pedido_id  UUID PRIMARY KEY REFERENCES pedidos(id_pedido),
    cliente_id UUID NOT NULL REFERENCES clientes(id_cliente)
);

CREATE TABLE pedido_sin_cuenta (
    pedido_id UUID PRIMARY KEY,
    canal     VARCHAR(10) NOT NULL DEFAULT 'MOSTRADOR' CHECK (canal = 'MOSTRADOR'),
    nombre    VARCHAR(200) NOT NULL DEFAULT 'Público general' CHECK (TRIM(nombre) <> ''),
    CONSTRAINT pedido_sin_cuenta_pedido_fkey FOREIGN KEY (pedido_id, canal)
        REFERENCES pedidos(id_pedido, canal) DEFERRABLE INITIALLY DEFERRED
);

CREATE TABLE pedido_entrega_domicilio (
    pedido_id    UUID PRIMARY KEY,
    tipo_entrega VARCHAR(10) NOT NULL DEFAULT 'DOMICILIO' CHECK (tipo_entrega = 'DOMICILIO'),
    direccion    TEXT NOT NULL CHECK (TRIM(direccion) <> ''),
    CONSTRAINT pedido_entrega_domicilio_pedido_fkey FOREIGN KEY (pedido_id, tipo_entrega)
        REFERENCES pedidos(id_pedido, tipo_entrega) DEFERRABLE INITIALLY DEFERRED
);

CREATE TABLE pedido_programacion (
    pedido_id      UUID PRIMARY KEY,
    canal          VARCHAR(10) NOT NULL DEFAULT 'EN_LINEA' CHECK (canal = 'EN_LINEA'),
    fecha_estimada TIMESTAMPTZ NOT NULL,
    fecha_registro TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT pedido_programacion_pedido_fkey FOREIGN KEY (pedido_id, canal)
        REFERENCES pedidos(id_pedido, canal) DEFERRABLE INITIALLY DEFERRED
);

CREATE TABLE pedido_cancelacion (
    pedido_id     UUID PRIMARY KEY,
    estatus       VARCHAR(20) NOT NULL DEFAULT 'CANCELADO' CHECK (estatus = 'CANCELADO'),
    cancelado_por VARCHAR(10) NOT NULL CHECK (cancelado_por IN ('CLIENTE', 'PROVEEDOR', 'SISTEMA')),
    motivo        TEXT CHECK (TRIM(motivo) <> ''),
    CONSTRAINT pedido_cancelacion_pedido_fkey FOREIGN KEY (pedido_id, estatus)
        REFERENCES pedidos(id_pedido, estatus) DEFERRABLE INITIALLY DEFERRED,
    CONSTRAINT pedido_cancelacion_motivo_proveedor CHECK (cancelado_por <> 'PROVEEDOR' OR motivo IS NOT NULL)
);

-- 6. Se pasan los datos
INSERT INTO pedido_cliente (pedido_id, cliente_id)
SELECT id_pedido, cliente_id FROM pedidos WHERE cliente_id IS NOT NULL;

INSERT INTO pedido_sin_cuenta (pedido_id, nombre)
SELECT id_pedido, COALESCE(NULLIF(TRIM(nombre_comprador), ''), 'Público general')
FROM pedidos WHERE cliente_id IS NULL;   -- solo MOSTRADOR (lo garantizaba un CHECK)

INSERT INTO pedido_entrega_domicilio (pedido_id, direccion)
SELECT id_pedido, direccion_entrega FROM pedidos WHERE tipo_entrega = 'DOMICILIO';

INSERT INTO pedido_programacion (pedido_id, fecha_estimada)
SELECT id_pedido, fecha_entrega_estimada FROM pedidos
WHERE canal = 'EN_LINEA' AND fecha_entrega_estimada IS NOT NULL;

INSERT INTO pedido_cancelacion (pedido_id, cancelado_por, motivo)
SELECT id_pedido, cancelado_por, NULLIF(TRIM(motivo_cancelacion), '')
FROM pedidos WHERE estatus = 'CANCELADO';

-- 7. Se quitan las columnas (sus CHECKs e índices se van con ellas) y la regla de mostrador
--    se reemplaza por la nueva
ALTER TABLE pedidos
    DROP CONSTRAINT IF EXISTS pedidos_mostrador_entregado,
    DROP CONSTRAINT IF EXISTS pedidos_check2,
    DROP COLUMN cliente_id,
    DROP COLUMN nombre_comprador,
    DROP COLUMN direccion_entrega,
    DROP COLUMN fecha_entrega_estimada,
    DROP COLUMN fecha_por_validar,
    DROP COLUMN fecha_en_proceso,
    DROP COLUMN fecha_en_envio,
    DROP COLUMN fecha_entrega_real,
    DROP COLUMN fecha_cancelacion,
    DROP COLUMN cancelado_por,
    DROP COLUMN motivo_cancelacion,
    ADD CONSTRAINT pedidos_mostrador_en_local
        CHECK (canal <> 'MOSTRADOR' OR (estatus IN ('ENTREGADO', 'CANCELADO') AND tipo_entrega = 'EN_LOCAL'));

CREATE INDEX ix_pedido_cliente_cliente ON pedido_cliente (cliente_id);

COMMENT ON COLUMN clientes.direccion_predeterminada IS 'Dirección del registro; cada pedido guarda la suya en pedido_entrega_domicilio.';
COMMENT ON TABLE pedido_cliente IS 'Comprador con cuenta. Obligatorio en EN_LINEA.';
COMMENT ON TABLE pedido_sin_cuenta IS 'Comprador sin cuenta de una venta de mostrador.';
COMMENT ON TABLE pedido_entrega_domicilio IS 'Dirección de entrega de los pedidos a domicilio.';
COMMENT ON TABLE pedido_programacion IS 'Fecha comprometida de entrega o recolección (EN_LINEA, desde EN_PROCESO).';
COMMENT ON TABLE pedido_cancelacion IS 'Quién canceló el pedido y por qué.';
COMMENT ON TABLE pedido_historial IS 'Cada cambio de estatus de un pedido, con su fecha.';

COMMIT;
