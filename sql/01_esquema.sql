CREATE EXTENSION IF NOT EXISTS "pgcrypto";

CREATE TYPE categoria_postre AS ENUM (
    'Pasteles',
    'Gelatinas y Flanes',
    'Helados',
    'Galletas',
    'Mousse y Cremas',
    'Panadería Dulce'
);

CREATE TABLE distribuidores (
    id_distribuidor      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    nombre_marca         VARCHAR(100) NOT NULL CHECK (TRIM(nombre_marca) <> ''),
    nombre_encargado     VARCHAR(200) NOT NULL CHECK (TRIM(nombre_encargado) <> ''),
    correo               TEXT NOT NULL UNIQUE
                         CHECK (correo ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND correo = LOWER(correo)),
    contrasena           TEXT NOT NULL,
    telefono             VARCHAR(10) NOT NULL CHECK (telefono ~ '^[0-9]{10}$'),
    direccion_local      TEXT NOT NULL CHECK (TRIM(direccion_local) <> ''),
    terminos_condiciones BOOLEAN NOT NULL DEFAULT FALSE CHECK (terminos_condiciones),
    banco                VARCHAR(100) CHECK (TRIM(banco) <> ''),
    titular              VARCHAR(200) CHECK (TRIM(titular) <> ''),
    clabe                VARCHAR(18)  CHECK (clabe ~ '^[0-9]{18}$'),
    porcentaje_anticipo  NUMERIC(5,2) NOT NULL DEFAULT 50
                         CHECK (porcentaje_anticipo > 0 AND porcentaje_anticipo <= 100),
    fecha_registro       TIMESTAMPTZ NOT NULL DEFAULT now(),
    imagen_url           TEXT CHECK (TRIM(imagen_url) <> ''),
    CHECK ((banco IS NULL) = (titular IS NULL) AND (banco IS NULL) = (clabe IS NULL))
);

CREATE TABLE clientes (
    id_cliente               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    nombre                   VARCHAR(200) NOT NULL CHECK (TRIM(nombre) <> ''),
    nombre_encargado         VARCHAR(200) CHECK (TRIM(nombre_encargado) <> ''),
    correo                   TEXT NOT NULL UNIQUE
                             CHECK (correo ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND correo = LOWER(correo)),
    contrasena               TEXT NOT NULL,
    telefono                 VARCHAR(10) NOT NULL CHECK (telefono ~ '^[0-9]{10}$'),
    direccion_predeterminada TEXT CHECK (TRIM(direccion_predeterminada) <> ''),
    fecha_registro           TIMESTAMPTZ NOT NULL DEFAULT now(),
    imagen_url               TEXT CHECK (TRIM(imagen_url) <> '')
);

CREATE TABLE productos (
    id_producto          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    id_distribuidor      UUID NOT NULL REFERENCES distribuidores(id_distribuidor),
    nombre               VARCHAR(255) NOT NULL CHECK (TRIM(nombre) <> ''),
    imagen_url           TEXT NOT NULL CHECK (TRIM(imagen_url) <> ''),
    unidad_medida        VARCHAR(20) NOT NULL CHECK (unidad_medida IN ('KG', 'L', 'PZ')),
    tamano               VARCHAR(20) CHECK (tamano IN ('PEQUEÑO', 'MEDIANO', 'GRANDE')),
    precio_unitario      NUMERIC(10,2) NOT NULL CHECK (precio_unitario > 0),
    codigo_generado      VARCHAR(12) NOT NULL,
    categoria            categoria_postre NOT NULL,
    descripcion_producto TEXT,
    activo               BOOLEAN NOT NULL DEFAULT TRUE,
    fecha_creacion       TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (id_distribuidor, codigo_generado)
);

CREATE UNIQUE INDEX ux_productos_no_duplicados
    ON productos (id_distribuidor, LOWER(TRIM(nombre)), unidad_medida, COALESCE(tamano, ''));

CREATE TABLE stock (
    id_stock         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    stock            INT NOT NULL,
    cantidad_inicial INT NOT NULL CHECK (cantidad_inicial > 0),
    caducidad        TIMESTAMPTZ NOT NULL,
    CHECK (stock <= cantidad_inicial)
);

CREATE TABLE productos_stock (
    id_producto_stock UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    id_producto       UUID NOT NULL REFERENCES productos(id_producto),
    stock_id          UUID NOT NULL UNIQUE REFERENCES stock(id_stock),
    fecha_registro    TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE pedidos (
    id_pedido           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    canal               VARCHAR(10) NOT NULL DEFAULT 'EN_LINEA'
                        CHECK (canal IN ('EN_LINEA', 'MOSTRADOR')),
    distribuidor_id     UUID NOT NULL REFERENCES distribuidores(id_distribuidor),
    estatus             VARCHAR(20) NOT NULL DEFAULT 'PENDIENTE'
                        CHECK (estatus IN ('PENDIENTE', 'POR_VALIDAR', 'EN_PROCESO',
                                           'EN_ENVIO', 'ENTREGADO', 'CANCELADO')),
    tipo_entrega        VARCHAR(10) NOT NULL DEFAULT 'DOMICILIO'
                        CHECK (tipo_entrega IN ('DOMICILIO', 'EN_LOCAL')),
    fecha_realizacion   TIMESTAMPTZ NOT NULL DEFAULT now(),
    fecha_actualizacion TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT pedidos_id_canal_key   UNIQUE (id_pedido, canal),
    CONSTRAINT pedidos_id_entrega_key UNIQUE (id_pedido, tipo_entrega),
    CONSTRAINT pedidos_id_estatus_key UNIQUE (id_pedido, estatus),
    CONSTRAINT pedidos_mostrador_en_local
        CHECK (canal <> 'MOSTRADOR' OR (estatus IN ('ENTREGADO', 'CANCELADO') AND tipo_entrega = 'EN_LOCAL'))
);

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
    anticipo_retenido BOOLEAN NOT NULL DEFAULT false,
    CONSTRAINT pedido_cancelacion_motivo_proveedor CHECK (cancelado_por <> 'PROVEEDOR' OR motivo IS NOT NULL),
    CONSTRAINT pedido_cancelacion_retencion_cliente CHECK (NOT anticipo_retenido OR cancelado_por = 'CLIENTE')
);

CREATE TABLE detalle_pedidos (
    pedido_id       UUID NOT NULL REFERENCES pedidos(id_pedido),
    producto_id     UUID NOT NULL REFERENCES productos(id_producto),
    cantidad        INT NOT NULL CHECK (cantidad > 0),
    precio_unitario NUMERIC(10,2) NOT NULL CHECK (precio_unitario > 0),
    subtotal        NUMERIC(12,2) GENERATED ALWAYS AS (cantidad * precio_unitario) STORED,
    PRIMARY KEY (pedido_id, producto_id)
);

CREATE TABLE detalle_pedido_lotes (
    pedido_id   UUID NOT NULL,
    producto_id UUID NOT NULL,
    stock_id    UUID NOT NULL REFERENCES stock(id_stock),
    cantidad    INT NOT NULL CHECK (cantidad > 0),
    PRIMARY KEY (pedido_id, producto_id, stock_id),
    FOREIGN KEY (pedido_id, producto_id) REFERENCES detalle_pedidos(pedido_id, producto_id)
);

CREATE TABLE pagos (
    id_pago                   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    pedido_id                 UUID NOT NULL REFERENCES pedidos(id_pedido),
    tipo                      VARCHAR(10) NOT NULL CHECK (tipo IN ('ANTICIPO', 'FINAL')),
    monto                     NUMERIC(12,2) NOT NULL CHECK (monto > 0),
    estado                    VARCHAR(20) NOT NULL DEFAULT 'PENDIENTE'
                              CHECK (estado IN ('PENDIENTE', 'POR_VALIDAR', 'CONFIRMADO',
                                                'RECHAZADO', 'ANULADO')),
    metodo                    VARCHAR(20) NOT NULL DEFAULT 'TRANSFERENCIA'
                              CHECK (metodo IN ('TRANSFERENCIA', 'EFECTIVO', 'TARJETA')),
    referencia                VARCHAR(20) NOT NULL,
    comprobante_url           TEXT,
    motivo_rechazo            TEXT,
    fecha_creacion            TIMESTAMPTZ NOT NULL DEFAULT now(),
    fecha_comprobante         TIMESTAMPTZ,
    fecha_validacion          TIMESTAMPTZ,
    comprobante_reembolso_url TEXT,
    fecha_reembolso           TIMESTAMPTZ,
    fecha_actualizacion       TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (pedido_id, tipo),

    CHECK (tipo = 'FINAL' OR metodo = 'TRANSFERENCIA'),
    CHECK (comprobante_url IS NULL OR comprobante_url ~* '\.(jpe?g|png|pdf)(\?.*)?$'),
    CHECK (comprobante_reembolso_url IS NULL OR comprobante_reembolso_url ~* '\.(jpe?g|png|pdf)(\?.*)?$'),
    CHECK (NOT (metodo = 'TRANSFERENCIA' AND estado IN ('POR_VALIDAR', 'CONFIRMADO'))
           OR comprobante_url IS NOT NULL),
    CHECK (estado <> 'POR_VALIDAR' OR fecha_comprobante IS NOT NULL),
    CHECK (estado NOT IN ('CONFIRMADO', 'RECHAZADO') OR fecha_validacion IS NOT NULL),
    CHECK (estado <> 'RECHAZADO' OR (metodo = 'TRANSFERENCIA' AND TRIM(COALESCE(motivo_rechazo, '')) <> '')),
    CHECK ((fecha_reembolso IS NULL) = (comprobante_reembolso_url IS NULL)),
    CHECK (fecha_reembolso IS NULL OR estado = 'CONFIRMADO')
);

CREATE TABLE pedido_historial (
    id_historial     BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    pedido_id        UUID NOT NULL REFERENCES pedidos(id_pedido),
    estatus_anterior VARCHAR(20),
    estatus_nuevo    VARCHAR(20) NOT NULL,
    fecha            TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX ix_productos_dist             ON productos (id_distribuidor);
CREATE INDEX ix_productos_stock_prod       ON productos_stock (id_producto);
CREATE INDEX ix_stock_caducidad            ON stock (caducidad);
CREATE INDEX ix_pedido_cliente_cliente     ON pedido_cliente (cliente_id);
CREATE INDEX ix_pedidos_distribuidor       ON pedidos (distribuidor_id, estatus);
CREATE INDEX ix_pedidos_fecha              ON pedidos (distribuidor_id, fecha_realizacion DESC);
CREATE INDEX ix_detalle_pedidos_producto   ON detalle_pedidos (producto_id);
CREATE INDEX ix_detalle_pedido_lotes_stock ON detalle_pedido_lotes (stock_id);
CREATE INDEX ix_pagos_pedido               ON pagos (pedido_id);
CREATE INDEX ix_pagos_estado               ON pagos (estado);
CREATE INDEX ix_pedido_historial_pedido    ON pedido_historial (pedido_id, fecha);

COMMENT ON TABLE clientes IS 'Cafeterías (un negocio = una cuenta).';
COMMENT ON COLUMN clientes.nombre IS 'Nombre del negocio (la cafetería).';
COMMENT ON COLUMN clientes.direccion_predeterminada IS 'Dirección del registro; cada pedido guarda la suya en pedido_entrega_domicilio.';
COMMENT ON COLUMN stock.stock IS 'Unidades disponibles. Puede quedar negativo: se vendió más de lo que había y queda por surtir.';
COMMENT ON COLUMN stock.cantidad_inicial IS 'Unidades con las que se registró el lote (barra de disponibilidad).';
COMMENT ON COLUMN pedidos.canal IS 'EN_LINEA (app) o MOSTRADOR (venta directa, un solo pago).';
COMMENT ON COLUMN pedidos.fecha_realizacion IS 'Etapa PENDIENTE: cuándo se creó el pedido.';
COMMENT ON TABLE pedido_cliente IS 'Comprador con cuenta. Obligatorio en EN_LINEA.';
COMMENT ON TABLE pedido_sin_cuenta IS 'Comprador sin cuenta de una venta de mostrador.';
COMMENT ON TABLE pedido_entrega_domicilio IS 'Dirección de entrega de los pedidos a domicilio.';
COMMENT ON TABLE pedido_programacion IS 'Fecha comprometida de entrega o recolección (EN_LINEA, desde EN_PROCESO).';
COMMENT ON TABLE pedido_cancelacion IS 'Quién canceló el pedido y por qué.';
COMMENT ON COLUMN pagos.metodo IS 'TRANSFERENCIA (con comprobante), EFECTIVO o TARJETA (terminal en el local).';
COMMENT ON TABLE pedido_historial IS 'Cada cambio de estatus de un pedido, con su fecha.';
