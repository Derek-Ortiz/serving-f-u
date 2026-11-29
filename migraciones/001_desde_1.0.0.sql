-- =====================================================================
-- Serving for you · Migración de squema-1.0.0 a la versión definitiva
--
-- Para una base que YA tiene datos (la que usaba el backend). Conserva todo lo que existe.
-- No se ejecuta a mano: deploy/migrar.sh la aplica cuando detecta una base 1.0.0, hace un
-- respaldo antes y después vuelve a cargar sql/02 y sql/03.
-- Todo corre en una sola transacción: si algo falla, la base queda exactamente como estaba.
-- =====================================================================
\set ON_ERROR_STOP on
BEGIN;

-- ---------------------------------------------------------------- distribuidores
UPDATE distribuidores SET correo = LOWER(correo) WHERE correo <> LOWER(correo);
ALTER TABLE distribuidores
    ADD COLUMN fecha_registro TIMESTAMPTZ NOT NULL DEFAULT now(),
    ADD CONSTRAINT distribuidores_correo_minusculas CHECK (correo = LOWER(correo));

-- ---------------------------------------------------------------- clientes
UPDATE clientes SET correo = LOWER(correo) WHERE correo <> LOWER(correo);
ALTER TABLE clientes
    ADD COLUMN nombre_encargado VARCHAR(200) CHECK (TRIM(nombre_encargado) <> ''),
    ADD COLUMN direccion_predeterminada TEXT CHECK (TRIM(direccion_predeterminada) <> ''),
    ADD COLUMN fecha_registro TIMESTAMPTZ NOT NULL DEFAULT now(),
    ADD CONSTRAINT clientes_correo_check
        CHECK (correo ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND correo = LOWER(correo));

-- ---------------------------------------------------------------- productos
ALTER TABLE productos
    ALTER COLUMN precio_unitario TYPE NUMERIC(10,2) USING ROUND(precio_unitario::numeric, 2),
    DROP CONSTRAINT productos_precio_unitario_check,
    ADD CONSTRAINT productos_precio_unitario_check CHECK (precio_unitario > 0),
    ADD COLUMN fecha_creacion TIMESTAMPTZ NOT NULL DEFAULT now(),
    ADD CONSTRAINT productos_imagen_url_check CHECK (TRIM(imagen_url) <> '');

-- ---------------------------------------------------------------- lotes
-- La cantidad inicial de los lotes existentes: lo que queda + lo apartado en pedidos no cancelados
ALTER TABLE stock ADD COLUMN cantidad_inicial INT;
UPDATE stock s SET cantidad_inicial = GREATEST(1, s.stock + COALESCE((
    SELECT SUM(dpl.cantidad)
    FROM detalle_pedido_lotes dpl JOIN pedidos p ON p.id_pedido = dpl.pedido_id
    WHERE dpl.stock_id = s.id_stock AND p.estatus <> 'CANCELADO'), 0));
ALTER TABLE stock
    ALTER COLUMN cantidad_inicial SET NOT NULL,
    ADD CONSTRAINT stock_cantidad_inicial_check CHECK (cantidad_inicial > 0),
    ADD CONSTRAINT stock_check CHECK (stock <= cantidad_inicial);

ALTER TABLE productos_stock ADD CONSTRAINT productos_stock_stock_id_key UNIQUE (stock_id);

-- ---------------------------------------------------------------- pedidos
ALTER TABLE pedidos
    ADD COLUMN canal VARCHAR(10) NOT NULL DEFAULT 'EN_LINEA'
        CHECK (canal IN ('EN_LINEA', 'MANUAL', 'MOSTRADOR')),
    ADD COLUMN nombre_comprador VARCHAR(200) CHECK (TRIM(nombre_comprador) <> ''),
    ADD COLUMN tipo_entrega VARCHAR(10) NOT NULL DEFAULT 'DOMICILIO'
        CHECK (tipo_entrega IN ('DOMICILIO', 'EN_LOCAL')),
    ADD COLUMN fecha_por_validar TIMESTAMPTZ,
    ADD COLUMN fecha_en_proceso TIMESTAMPTZ,
    ADD COLUMN fecha_en_envio TIMESTAMPTZ,
    ADD COLUMN fecha_actualizacion TIMESTAMPTZ NOT NULL DEFAULT now(),
    ALTER COLUMN cliente_id DROP NOT NULL,
    ALTER COLUMN direccion_entrega DROP NOT NULL;

-- Ventas de mostrador ya registradas: un solo pago FINAL confirmado y sin ANTICIPO
UPDATE pedidos p SET canal = 'MOSTRADOR', tipo_entrega = 'EN_LOCAL'
WHERE NOT EXISTS (SELECT 1 FROM pagos g WHERE g.pedido_id = p.id_pedido AND g.tipo = 'ANTICIPO')
  AND EXISTS (SELECT 1 FROM pagos g WHERE g.pedido_id = p.id_pedido AND g.tipo = 'FINAL'
              AND g.estado = 'CONFIRMADO');

-- Fecha de cada etapa para los pedidos existentes, con lo que sí se guardaba:
--   POR_VALIDAR = cuándo se subió el comprobante del anticipo
--   EN_PROCESO  = cuándo se validó el anticipo
--   EN_ENVIO    = no se guardaba: se usa la fecha estimada de entrega (o la de entrega real)
UPDATE pedidos p SET fecha_por_validar = a.fecha_comprobante
FROM pagos a
WHERE a.pedido_id = p.id_pedido AND a.tipo = 'ANTICIPO' AND a.fecha_comprobante IS NOT NULL;

UPDATE pedidos p SET fecha_en_proceso = a.fecha_validacion
FROM pagos a
WHERE a.pedido_id = p.id_pedido AND a.tipo = 'ANTICIPO' AND a.estado = 'CONFIRMADO'
  AND p.canal <> 'MOSTRADOR';

UPDATE pedidos SET fecha_por_validar = fecha_realizacion AT TIME ZONE 'UTC'
WHERE estatus = 'POR_VALIDAR' AND fecha_por_validar IS NULL;
UPDATE pedidos SET fecha_en_proceso = COALESCE(fecha_por_validar, fecha_realizacion AT TIME ZONE 'UTC')
WHERE canal <> 'MOSTRADOR' AND estatus IN ('EN_PROCESO', 'EN_ENVIO', 'ENTREGADO')
  AND fecha_en_proceso IS NULL;
UPDATE pedidos SET fecha_en_envio = COALESCE(fecha_entrega_real, fecha_entrega_estimada, now())
WHERE estatus = 'EN_ENVIO';
UPDATE pedidos SET fecha_cancelacion = fecha_realizacion AT TIME ZONE 'UTC'
WHERE estatus = 'CANCELADO' AND fecha_cancelacion IS NULL;

ALTER TABLE pedidos
    ADD CONSTRAINT pedidos_cliente_o_mostrador CHECK (cliente_id IS NOT NULL OR canal = 'MOSTRADOR'),
    ADD CONSTRAINT pedidos_direccion_si_domicilio CHECK (tipo_entrega = 'EN_LOCAL' OR direccion_entrega IS NOT NULL),
    ADD CONSTRAINT pedidos_mostrador_entregado CHECK (canal <> 'MOSTRADOR' OR estatus IN ('ENTREGADO', 'CANCELADO')),
    ADD CONSTRAINT pedidos_por_validar_con_fecha CHECK (estatus <> 'POR_VALIDAR' OR fecha_por_validar IS NOT NULL),
    ADD CONSTRAINT pedidos_en_proceso_con_fecha CHECK (canal = 'MOSTRADOR'
        OR estatus NOT IN ('EN_PROCESO', 'EN_ENVIO', 'ENTREGADO') OR fecha_en_proceso IS NOT NULL),
    ADD CONSTRAINT pedidos_en_envio_con_fecha CHECK (estatus <> 'EN_ENVIO' OR fecha_en_envio IS NOT NULL),
    ADD CONSTRAINT pedidos_cancelado_con_fecha CHECK ((estatus = 'CANCELADO') = (fecha_cancelacion IS NOT NULL));

-- ---------------------------------------------------------------- detalle
ALTER TABLE detalle_pedidos
    ALTER COLUMN precio_unitario TYPE NUMERIC(10,2) USING ROUND(precio_unitario::numeric, 2),
    DROP CONSTRAINT detalle_pedidos_precio_unitario_check,
    ADD CONSTRAINT detalle_pedidos_precio_unitario_check CHECK (precio_unitario > 0);
ALTER TABLE detalle_pedidos
    ADD COLUMN subtotal NUMERIC(12,2) GENERATED ALWAYS AS (cantidad * precio_unitario) STORED;

-- ---------------------------------------------------------------- pagos
-- Fechas que ahora son obligatorias según el estado
UPDATE pagos SET fecha_comprobante = COALESCE(fecha_comprobante, fecha_creacion)
WHERE estado = 'POR_VALIDAR' AND fecha_comprobante IS NULL;
UPDATE pagos SET fecha_validacion = COALESCE(fecha_comprobante, fecha_creacion)
WHERE estado IN ('CONFIRMADO', 'RECHAZADO') AND fecha_validacion IS NULL;

ALTER TABLE pagos
    ALTER COLUMN monto TYPE NUMERIC(12,2) USING ROUND(monto::numeric, 2),
    DROP CONSTRAINT pagos_monto_check,
    ADD CONSTRAINT pagos_monto_check CHECK (monto > 0),
    ALTER COLUMN fecha_creacion SET DEFAULT now(),
    DROP CONSTRAINT pagos_metodo_check,
    ADD CONSTRAINT pagos_metodo_check CHECK (metodo IN ('TRANSFERENCIA', 'EFECTIVO', 'TARJETA')),
    ADD COLUMN fecha_actualizacion TIMESTAMPTZ NOT NULL DEFAULT now(),
    ADD CONSTRAINT pagos_reembolso_url_check
        CHECK (comprobante_reembolso_url IS NULL OR comprobante_reembolso_url ~* '\.(jpe?g|png|pdf)(\?.*)?$'),
    ADD CONSTRAINT pagos_por_validar_con_fecha CHECK (estado <> 'POR_VALIDAR' OR fecha_comprobante IS NOT NULL),
    ADD CONSTRAINT pagos_validado_con_fecha
        CHECK (estado NOT IN ('CONFIRMADO', 'RECHAZADO') OR fecha_validacion IS NOT NULL),
    ADD CONSTRAINT pagos_rechazo_transferencia CHECK (estado <> 'RECHAZADO' OR metodo = 'TRANSFERENCIA'),
    ADD CONSTRAINT pagos_reembolso_completo CHECK ((fecha_reembolso IS NULL) = (comprobante_reembolso_url IS NULL)),
    ADD CONSTRAINT pagos_reembolso_de_cobrado CHECK (fecha_reembolso IS NULL OR estado = 'CONFIRMADO');

-- ---------------------------------------------------------------- bitácora
CREATE TABLE pedido_historial (
    id_historial     BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    pedido_id        UUID NOT NULL REFERENCES pedidos(id_pedido),
    estatus_anterior VARCHAR(20),
    estatus_nuevo    VARCHAR(20) NOT NULL,
    fecha            TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- Los pedidos existentes entran con su estatus actual (no se conoce su historia anterior)
INSERT INTO pedido_historial (pedido_id, estatus_anterior, estatus_nuevo, fecha)
SELECT id_pedido, NULL, estatus, fecha_realizacion AT TIME ZONE 'UTC' FROM pedidos;

-- ---------------------------------------------------------------- índices
CREATE INDEX ix_stock_caducidad            ON stock (caducidad);
CREATE INDEX ix_pedidos_fecha              ON pedidos (distribuidor_id, fecha_realizacion DESC);
CREATE INDEX ix_detalle_pedidos_producto   ON detalle_pedidos (producto_id);
CREATE INDEX ix_detalle_pedido_lotes_stock ON detalle_pedido_lotes (stock_id);
CREATE INDEX ix_pagos_estado               ON pagos (estado);
CREATE INDEX ix_pedido_historial_pedido    ON pedido_historial (pedido_id, fecha);

-- ---------------------------------------------------------------- documentación
COMMENT ON TABLE clientes IS 'Cafeterías (un negocio = una cuenta).';
COMMENT ON COLUMN clientes.nombre IS 'Nombre del negocio (la cafetería).';
COMMENT ON COLUMN clientes.direccion_predeterminada IS 'Dirección del registro; cada pedido guarda la suya en direccion_entrega.';
COMMENT ON COLUMN stock.cantidad_inicial IS 'Unidades con las que se registró el lote (barra de disponibilidad).';
COMMENT ON COLUMN pedidos.canal IS 'EN_LINEA (app), MANUAL (capturado por el distribuidor) o MOSTRADOR (venta directa, un solo pago).';
COMMENT ON COLUMN pedidos.nombre_comprador IS 'Nombre del comprador sin cuenta en una venta de mostrador.';
COMMENT ON COLUMN pedidos.fecha_realizacion IS 'Etapa PENDIENTE: cuándo se creó el pedido (UTC sin zona).';
COMMENT ON COLUMN pedidos.fecha_por_validar IS 'Etapa POR_VALIDAR: última vez que se envió el comprobante del anticipo.';
COMMENT ON COLUMN pedidos.fecha_en_proceso IS 'Etapa EN_PROCESO: cuándo se confirmó el anticipo y empezó la preparación.';
COMMENT ON COLUMN pedidos.fecha_en_envio IS 'Etapa EN_ENVIO: cuándo salió a ruta.';
COMMENT ON COLUMN pedidos.fecha_entrega_real IS 'Etapa ENTREGADO: cuándo se entregó.';
COMMENT ON COLUMN pedidos.fecha_cancelacion IS 'Etapa CANCELADO: cuándo se canceló.';
COMMENT ON COLUMN pagos.metodo IS 'TRANSFERENCIA (con comprobante), EFECTIVO o TARJETA (terminal en el local).';
COMMENT ON TABLE pedido_historial IS 'Cada cambio de estatus de un pedido, con su fecha.';

COMMIT;
