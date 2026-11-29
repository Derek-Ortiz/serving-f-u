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
-- La tabla pedidos guarda solo lo que todo pedido tiene; lo que depende del caso vive en
-- tablas 1 a 1 donde cada columna es obligatoria (generalización / especialización):
--
--   quién compra         pedido_cliente (cliente registrado)  o  pedido_sin_cuenta (solo MOSTRADOR)
--   a dónde se entrega   pedido_entrega_domicilio             (solo tipo_entrega = DOMICILIO)
--   cuándo se entrega    pedido_programacion                  (EN_LINEA, desde EN_PROCESO)
--   si se canceló        pedido_cancelacion                   (solo estatus = CANCELADO)
--   fecha de cada etapa  pedido_historial                     (la llena un trigger)
--
-- Las llaves compuestas (pedido_id, canal | tipo_entrega | estatus) impiden que un subtipo
-- se ligue al caso equivocado; que exista el que corresponde lo revisa un trigger diferido
-- al confirmar la transacción. La vista v_pedidos junta todo en una sola fila.
--
-- canal:
--   EN_LINEA  la cafetería compra desde la app: anticipo + saldo contra entrega.
--   MOSTRADOR venta directa en el local: un solo pago por el total, nace ENTREGADO.
-- tipo_entrega:
--   DOMICILIO se lleva a la dirección del pedido.   EN_LOCAL la recogen en el local.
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
    fecha_realizacion   TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,  -- UTC sin zona
    fecha_actualizacion TIMESTAMPTZ NOT NULL DEFAULT now(),            -- la mantiene un trigger

    -- Destino de las llaves compuestas de los subtipos
    CONSTRAINT pedidos_id_canal_key   UNIQUE (id_pedido, canal),
    CONSTRAINT pedidos_id_entrega_key UNIQUE (id_pedido, tipo_entrega),
    CONSTRAINT pedidos_id_estatus_key UNIQUE (id_pedido, estatus),
    -- Una venta de mostrador se entrega en el momento y en el local
    CONSTRAINT pedidos_mostrador_en_local
        CHECK (canal <> 'MOSTRADOR' OR (estatus IN ('ENTREGADO', 'CANCELADO') AND tipo_entrega = 'EN_LOCAL'))
);

-- Comprador con cuenta (siempre en EN_LINEA; opcional en MOSTRADOR)
CREATE TABLE pedido_cliente (
    pedido_id  UUID PRIMARY KEY REFERENCES pedidos(id_pedido),
    cliente_id UUID NOT NULL REFERENCES clientes(id_cliente)
);

-- Comprador sin cuenta: solo en una venta de mostrador
CREATE TABLE pedido_sin_cuenta (
    pedido_id UUID PRIMARY KEY,
    canal     VARCHAR(10) NOT NULL DEFAULT 'MOSTRADOR' CHECK (canal = 'MOSTRADOR'),
    nombre    VARCHAR(200) NOT NULL DEFAULT 'Público general' CHECK (TRIM(nombre) <> ''),
    CONSTRAINT pedido_sin_cuenta_pedido_fkey FOREIGN KEY (pedido_id, canal)
        REFERENCES pedidos(id_pedido, canal) DEFERRABLE INITIALLY DEFERRED
);

-- Dirección: solo cuando se entrega a domicilio
CREATE TABLE pedido_entrega_domicilio (
    pedido_id    UUID PRIMARY KEY,
    tipo_entrega VARCHAR(10) NOT NULL DEFAULT 'DOMICILIO' CHECK (tipo_entrega = 'DOMICILIO'),
    direccion    TEXT NOT NULL CHECK (TRIM(direccion) <> ''),
    CONSTRAINT pedido_entrega_domicilio_pedido_fkey FOREIGN KEY (pedido_id, tipo_entrega)
        REFERENCES pedidos(id_pedido, tipo_entrega) DEFERRABLE INITIALLY DEFERRED
);

-- Fecha comprometida de entrega (o de recolección en el local). La fija el distribuidor al
-- validar el anticipo; un pedido EN_LINEA no pasa a EN_PROCESO sin ella.
CREATE TABLE pedido_programacion (
    pedido_id      UUID PRIMARY KEY,
    canal          VARCHAR(10) NOT NULL DEFAULT 'EN_LINEA' CHECK (canal = 'EN_LINEA'),
    fecha_estimada TIMESTAMPTZ NOT NULL,
    fecha_registro TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT pedido_programacion_pedido_fkey FOREIGN KEY (pedido_id, canal)
        REFERENCES pedidos(id_pedido, canal) DEFERRABLE INITIALLY DEFERRED
);

-- Quién canceló y por qué (la fecha está en pedido_historial)
CREATE TABLE pedido_cancelacion (
    pedido_id     UUID PRIMARY KEY,
    estatus       VARCHAR(20) NOT NULL DEFAULT 'CANCELADO' CHECK (estatus = 'CANCELADO'),
    cancelado_por VARCHAR(10) NOT NULL CHECK (cancelado_por IN ('CLIENTE', 'PROVEEDOR', 'SISTEMA')),
    motivo        TEXT CHECK (TRIM(motivo) <> ''),   -- obligatorio solo si cancela el distribuidor
    CONSTRAINT pedido_cancelacion_pedido_fkey FOREIGN KEY (pedido_id, estatus)
        REFERENCES pedidos(id_pedido, estatus) DEFERRABLE INITIALLY DEFERRED,
    CONSTRAINT pedido_cancelacion_motivo_proveedor CHECK (cancelado_por <> 'PROVEEDOR' OR motivo IS NOT NULL)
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
-- EN_LINEA: ANTICIPO (siempre transferencia) + FINAL (saldo contra entrega).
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
-- Bitácora de estatus (la llena un trigger). Es la fuente de la fecha de cada etapa:
-- v_pedidos toma de aquí fecha_por_validar, fecha_en_proceso, fecha_en_envio,
-- fecha_entrega_real y fecha_cancelacion.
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
CREATE INDEX ix_pedido_cliente_cliente     ON pedido_cliente (cliente_id);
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
COMMENT ON COLUMN clientes.direccion_predeterminada IS 'Dirección del registro; cada pedido guarda la suya en pedido_entrega_domicilio.';
COMMENT ON COLUMN stock.stock IS 'Unidades disponibles. Puede quedar negativo: se vendió más de lo que había y queda por surtir.';
COMMENT ON COLUMN stock.cantidad_inicial IS 'Unidades con las que se registró el lote (barra de disponibilidad).';
COMMENT ON COLUMN pedidos.canal IS 'EN_LINEA (app) o MOSTRADOR (venta directa, un solo pago).';
COMMENT ON COLUMN pedidos.fecha_realizacion IS 'Etapa PENDIENTE: cuándo se creó el pedido (UTC sin zona).';
COMMENT ON TABLE pedido_cliente IS 'Comprador con cuenta. Obligatorio en EN_LINEA.';
COMMENT ON TABLE pedido_sin_cuenta IS 'Comprador sin cuenta de una venta de mostrador.';
COMMENT ON TABLE pedido_entrega_domicilio IS 'Dirección de entrega de los pedidos a domicilio.';
COMMENT ON TABLE pedido_programacion IS 'Fecha comprometida de entrega o recolección (EN_LINEA, desde EN_PROCESO).';
COMMENT ON TABLE pedido_cancelacion IS 'Quién canceló el pedido y por qué.';
COMMENT ON COLUMN pagos.metodo IS 'TRANSFERENCIA (con comprobante), EFECTIVO o TARJETA (terminal en el local).';
COMMENT ON TABLE pedido_historial IS 'Cada cambio de estatus de un pedido, con su fecha.';
