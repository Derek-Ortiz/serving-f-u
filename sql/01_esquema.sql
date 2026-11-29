-- =====================================================================
-- Serving for you · Base de datos definitiva
-- 01_esquema.sql: tipos, tablas, restricciones e índices.
--
-- Se ejecuta DENTRO de la base ya creada (por ejemplo "serving"):
--   psql -d serving -v ON_ERROR_STOP=1 -f 01_esquema.sql
--
-- Convenciones
--   * Dinero: NUMERIC(12,2) en pesos (MXN). Nunca REAL (pierde centavos).
--   * Fechas con zona (TIMESTAMPTZ), salvo tres columnas que el backend maneja como
--     UTC sin zona: pedidos.fecha_realizacion, stock.caducidad y productos_stock.fecha_registro.
--   * Correos siempre en minúsculas (el backend los normaliza al registrar).
-- =====================================================================

CREATE EXTENSION IF NOT EXISTS "pgcrypto";   -- gen_random_uuid()

CREATE TYPE categoria_postre AS ENUM (
    'Pasteles',
    'Gelatinas y Flanes',
    'Helados',
    'Galletas',
    'Mousse y Cremas',
    'Panadería Dulce'
);

-- ---------------------------------------------------------------------
-- Usuarios
-- ---------------------------------------------------------------------
CREATE TABLE distribuidores (
    id_distribuidor      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    nombre_marca         VARCHAR(100) NOT NULL CHECK (TRIM(nombre_marca) <> ''),
    nombre_encargado     VARCHAR(200) NOT NULL CHECK (TRIM(nombre_encargado) <> ''),
    correo               TEXT NOT NULL UNIQUE
                         CHECK (correo ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND correo = LOWER(correo)),
    contrasena           TEXT NOT NULL,                       -- hash argon2, nunca texto plano
    telefono             VARCHAR(10) NOT NULL CHECK (telefono ~ '^[0-9]{10}$'),
    direccion_local      TEXT NOT NULL CHECK (TRIM(direccion_local) <> ''),
    terminos_condiciones BOOLEAN NOT NULL DEFAULT FALSE CHECK (terminos_condiciones),
    -- Datos bancarios para recibir transferencias: los tres juntos o ninguno
    banco                VARCHAR(100) CHECK (TRIM(banco) <> ''),
    titular              VARCHAR(200) CHECK (TRIM(titular) <> ''),
    clabe                VARCHAR(18)  CHECK (clabe ~ '^[0-9]{18}$'),
    porcentaje_anticipo  NUMERIC(5,2) NOT NULL DEFAULT 50
                         CHECK (porcentaje_anticipo > 0 AND porcentaje_anticipo <= 100),
    fecha_registro       TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK ((banco IS NULL) = (titular IS NULL) AND (banco IS NULL) = (clabe IS NULL))
);

-- Un cliente es una cafetería (el negocio). Cada negocio es una sola cuenta: no hay sucursales.
CREATE TABLE clientes (
    id_cliente               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    nombre                   VARCHAR(200) NOT NULL CHECK (TRIM(nombre) <> ''),  -- nombre del negocio
    nombre_encargado         VARCHAR(200) CHECK (TRIM(nombre_encargado) <> ''), -- responsable (registro)
    correo                   TEXT NOT NULL UNIQUE
                             CHECK (correo ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND correo = LOWER(correo)),
    contrasena               TEXT NOT NULL,
    telefono                 VARCHAR(10) NOT NULL CHECK (telefono ~ '^[0-9]{10}$'),
    direccion_predeterminada TEXT CHECK (TRIM(direccion_predeterminada) <> ''), -- la del registro
    fecha_registro           TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Catálogo y lotes
-- ---------------------------------------------------------------------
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
    activo               BOOLEAN NOT NULL DEFAULT TRUE,     -- se desactiva en vez de borrar
    fecha_creacion       TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (id_distribuidor, codigo_generado)
);

-- Mismo nombre + unidad + tamaño no se repite dentro del catálogo de un distribuidor
CREATE UNIQUE INDEX ux_productos_no_duplicados
    ON productos (id_distribuidor, LOWER(TRIM(nombre)), unidad_medida, COALESCE(tamano, ''));

-- Un lote (stock) es una cantidad de un producto con una misma caducidad
CREATE TABLE stock (
    id_stock         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    stock            INT NOT NULL,   -- unidades disponibles hoy; negativo = vendido sin stock (por surtir)
    cantidad_inicial INT NOT NULL CHECK (cantidad_inicial > 0),       -- la llena un trigger
    caducidad        TIMESTAMP NOT NULL,                              -- UTC sin zona
    CHECK (stock <= cantidad_inicial)
);

-- Liga cada lote con su producto. Un lote pertenece a un solo producto.
CREATE TABLE productos_stock (
    id_producto_stock UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    id_producto       UUID NOT NULL REFERENCES productos(id_producto),
    stock_id          UUID NOT NULL UNIQUE REFERENCES stock(id_stock),
    fecha_registro    TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP     -- UTC sin zona
);

-- ---------------------------------------------------------------------
-- Pedidos
-- ---------------------------------------------------------------------
-- canal:
--   EN_LINEA  la cafetería compra desde la app: anticipo + saldo contra entrega.
--   MANUAL    el distribuidor captura el pedido de un cliente registrado (por ejemplo por
--             teléfono): mismo flujo que EN_LINEA.
--   MOSTRADOR venta directa en el local: un solo pago por el total, nace ENTREGADO.
--             El comprador puede no tener cuenta (cliente_id nulo, nombre_comprador opcional).
-- tipo_entrega:
--   DOMICILIO se lleva a direccion_entrega.   EN_LOCAL la recogen en el local del distribuidor.
CREATE TABLE pedidos (
    id_pedido              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    canal                  VARCHAR(10) NOT NULL DEFAULT 'EN_LINEA'
                           CHECK (canal IN ('EN_LINEA', 'MANUAL', 'MOSTRADOR')),
    cliente_id             UUID REFERENCES clientes(id_cliente),
    nombre_comprador       VARCHAR(200) CHECK (TRIM(nombre_comprador) <> ''),
    distribuidor_id        UUID NOT NULL REFERENCES distribuidores(id_distribuidor),
    estatus                VARCHAR(20) NOT NULL DEFAULT 'PENDIENTE'
                           CHECK (estatus IN ('PENDIENTE', 'POR_VALIDAR', 'EN_PROCESO',
                                              'EN_ENVIO', 'ENTREGADO', 'CANCELADO')),
    tipo_entrega           VARCHAR(10) NOT NULL DEFAULT 'DOMICILIO'
                           CHECK (tipo_entrega IN ('DOMICILIO', 'EN_LOCAL')),
    direccion_entrega      TEXT CHECK (TRIM(direccion_entrega) <> ''),
    fecha_entrega_estimada TIMESTAMPTZ,   -- la fija el distribuidor al validar el anticipo
    -- Fecha en que el pedido entró a cada etapa (las llena el trigger tg_pedidos_fechas_etapa)
    fecha_realizacion      TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,  -- PENDIENTE (UTC sin zona)
    fecha_por_validar      TIMESTAMPTZ,   -- POR_VALIDAR: el cliente envió el comprobante
    fecha_en_proceso       TIMESTAMPTZ,   -- EN_PROCESO: anticipo confirmado, en preparación
    fecha_en_envio         TIMESTAMPTZ,   -- EN_ENVIO: salió a ruta
    fecha_entrega_real     TIMESTAMPTZ,   -- ENTREGADO
    fecha_cancelacion      TIMESTAMPTZ,   -- CANCELADO
    cancelado_por          VARCHAR(10) CHECK (cancelado_por IN ('CLIENTE', 'PROVEEDOR', 'SISTEMA')),
    motivo_cancelacion     TEXT,
    fecha_actualizacion    TIMESTAMPTZ NOT NULL DEFAULT now(),  -- la mantiene un trigger

    -- Quién compra
    CHECK (cliente_id IS NOT NULL OR canal = 'MOSTRADOR'),
    -- Dónde se entrega
    CHECK (tipo_entrega = 'EN_LOCAL' OR direccion_entrega IS NOT NULL),
    -- Una venta de mostrador se entrega en el momento
    CHECK (canal <> 'MOSTRADOR' OR estatus IN ('ENTREGADO', 'CANCELADO')),
    -- Fechas coherentes con el estatus
    CHECK (fecha_entrega_estimada IS NULL OR fecha_entrega_estimada >= fecha_realizacion),
    CHECK (fecha_entrega_real     IS NULL OR fecha_entrega_real     >= fecha_realizacion),
    CHECK (estatus NOT IN ('EN_PROCESO', 'EN_ENVIO', 'ENTREGADO') OR fecha_entrega_estimada IS NOT NULL),
    -- Cada etapa alcanzada tiene su fecha (una venta de MOSTRADOR nace ENTREGADO: no pasa por
    -- POR_VALIDAR, EN_PROCESO ni EN_ENVIO)
    CHECK (estatus <> 'POR_VALIDAR' OR fecha_por_validar IS NOT NULL),
    CHECK (canal = 'MOSTRADOR' OR estatus NOT IN ('EN_PROCESO', 'EN_ENVIO', 'ENTREGADO')
           OR fecha_en_proceso IS NOT NULL),
    CHECK (estatus <> 'EN_ENVIO' OR fecha_en_envio IS NOT NULL),
    CHECK ((estatus = 'ENTREGADO') = (fecha_entrega_real IS NOT NULL)),
    -- Cancelación: quién, cuándo y (si es el distribuidor) por qué
    CHECK ((estatus = 'CANCELADO') = (cancelado_por IS NOT NULL)),
    CHECK ((estatus = 'CANCELADO') = (fecha_cancelacion IS NOT NULL)),
    CHECK (cancelado_por IS DISTINCT FROM 'PROVEEDOR' OR TRIM(COALESCE(motivo_cancelacion, '')) <> '')
);

-- Líneas del pedido con el precio congelado al momento de la compra
CREATE TABLE detalle_pedidos (
    pedido_id       UUID NOT NULL REFERENCES pedidos(id_pedido),
    producto_id     UUID NOT NULL REFERENCES productos(id_producto),
    cantidad        INT NOT NULL CHECK (cantidad > 0),
    precio_unitario NUMERIC(10,2) NOT NULL CHECK (precio_unitario > 0),
    subtotal        NUMERIC(12,2) GENERATED ALWAYS AS (cantidad * precio_unitario) STORED,
    PRIMARY KEY (pedido_id, producto_id)
);

-- De qué lotes salió cada línea (para devolver el stock exacto si se cancela)
CREATE TABLE detalle_pedido_lotes (
    pedido_id   UUID NOT NULL,
    producto_id UUID NOT NULL,
    stock_id    UUID NOT NULL REFERENCES stock(id_stock),
    cantidad    INT NOT NULL CHECK (cantidad > 0),
    PRIMARY KEY (pedido_id, producto_id, stock_id),
    FOREIGN KEY (pedido_id, producto_id) REFERENCES detalle_pedidos(pedido_id, producto_id)
);

-- ---------------------------------------------------------------------
-- Pagos
-- ---------------------------------------------------------------------
-- EN_LINEA / MANUAL: ANTICIPO (siempre transferencia) + FINAL (saldo contra entrega).
-- MOSTRADOR: un solo pago FINAL por el total, ya CONFIRMADO, sin ANTICIPO (lo valida un trigger).
-- metodo: TRANSFERENCIA exige comprobante; EFECTIVO y TARJETA (terminal en el local) no.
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
    referencia                VARCHAR(20) NOT NULL,   -- concepto de la transferencia (SFY-XXXXXXXX-A)
    comprobante_url           TEXT,
    motivo_rechazo            TEXT,
    fecha_creacion            TIMESTAMPTZ NOT NULL DEFAULT now(),
    fecha_comprobante         TIMESTAMPTZ,            -- cuándo se subió el comprobante
    fecha_validacion          TIMESTAMPTZ,            -- cuándo se confirmó o rechazó
    comprobante_reembolso_url TEXT,
    fecha_reembolso           TIMESTAMPTZ,
    fecha_actualizacion       TIMESTAMPTZ NOT NULL DEFAULT now(),  -- la mantiene un trigger
    UNIQUE (pedido_id, tipo),

    -- El anticipo siempre es por transferencia
    CHECK (tipo = 'FINAL' OR metodo = 'TRANSFERENCIA'),
    -- Comprobantes: imagen o PDF
    CHECK (comprobante_url IS NULL OR comprobante_url ~* '\.(jpe?g|png|pdf)(\?.*)?$'),
    CHECK (comprobante_reembolso_url IS NULL OR comprobante_reembolso_url ~* '\.(jpe?g|png|pdf)(\?.*)?$'),
    -- Una transferencia en revisión o confirmada necesita comprobante
    CHECK (NOT (metodo = 'TRANSFERENCIA' AND estado IN ('POR_VALIDAR', 'CONFIRMADO'))
           OR comprobante_url IS NOT NULL),
    -- Fechas que acompañan a cada estado
    CHECK (estado <> 'POR_VALIDAR' OR fecha_comprobante IS NOT NULL),
    CHECK (estado NOT IN ('CONFIRMADO', 'RECHAZADO') OR fecha_validacion IS NOT NULL),
    -- Solo se rechaza una transferencia, y con motivo
    CHECK (estado <> 'RECHAZADO' OR (metodo = 'TRANSFERENCIA' AND TRIM(COALESCE(motivo_rechazo, '')) <> '')),
    -- Reembolso: solo de un pago cobrado, con su comprobante y su fecha
    CHECK ((fecha_reembolso IS NULL) = (comprobante_reembolso_url IS NULL)),
    CHECK (fecha_reembolso IS NULL OR estado = 'CONFIRMADO')
);

-- ---------------------------------------------------------------------
-- Bitácora de estatus (la llena un trigger: fechas de cada paso del pedido)
-- ---------------------------------------------------------------------
CREATE TABLE pedido_historial (
    id_historial     BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    pedido_id        UUID NOT NULL REFERENCES pedidos(id_pedido),
    estatus_anterior VARCHAR(20),          -- NULL en el registro de creación
    estatus_nuevo    VARCHAR(20) NOT NULL,
    fecha            TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Índices
-- ---------------------------------------------------------------------
CREATE INDEX ix_productos_dist             ON productos (id_distribuidor);
CREATE INDEX ix_productos_stock_prod       ON productos_stock (id_producto);
CREATE INDEX ix_stock_caducidad            ON stock (caducidad);
CREATE INDEX ix_pedidos_cliente            ON pedidos (cliente_id);
CREATE INDEX ix_pedidos_distribuidor       ON pedidos (distribuidor_id, estatus);
CREATE INDEX ix_pedidos_fecha              ON pedidos (distribuidor_id, fecha_realizacion DESC);
CREATE INDEX ix_detalle_pedidos_producto   ON detalle_pedidos (producto_id);
CREATE INDEX ix_detalle_pedido_lotes_stock ON detalle_pedido_lotes (stock_id);
CREATE INDEX ix_pagos_pedido               ON pagos (pedido_id);
CREATE INDEX ix_pagos_estado               ON pagos (estado);
CREATE INDEX ix_pedido_historial_pedido    ON pedido_historial (pedido_id, fecha);

-- ---------------------------------------------------------------------
-- Documentación en la propia base (\d+ tabla la muestra)
-- ---------------------------------------------------------------------
COMMENT ON TABLE clientes IS 'Cafeterías (un negocio = una cuenta).';
COMMENT ON COLUMN clientes.nombre IS 'Nombre del negocio (la cafetería).';
COMMENT ON COLUMN clientes.direccion_predeterminada IS 'Dirección del registro; cada pedido guarda la suya en direccion_entrega.';
COMMENT ON COLUMN stock.stock IS 'Unidades disponibles. Puede quedar negativo: se vendió más de lo que había y queda por surtir.';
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
