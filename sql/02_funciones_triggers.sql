-- =====================================================================
-- Serving for you · Base de datos definitiva
-- 02_funciones_triggers.sql: reglas que una restricción CHECK no puede expresar.
-- Se puede volver a ejecutar sin problema (CREATE OR REPLACE / DROP TRIGGER IF EXISTS).
-- =====================================================================
SET client_min_messages = warning;

-- ---------------------------------------------------------------------
-- 1. fecha_actualizacion: se actualiza sola en cada UPDATE (pedidos y pagos)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tg_fecha_actualizacion() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    NEW.fecha_actualizacion := now();
    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_pedidos_fecha_actualizacion ON pedidos;
CREATE TRIGGER trg_pedidos_fecha_actualizacion
    BEFORE UPDATE ON pedidos
    FOR EACH ROW EXECUTE FUNCTION tg_fecha_actualizacion();

DROP TRIGGER IF EXISTS trg_pagos_fecha_actualizacion ON pagos;
CREATE TRIGGER trg_pagos_fecha_actualizacion
    BEFORE UPDATE ON pagos
    FOR EACH ROW EXECUTE FUNCTION tg_fecha_actualizacion();

-- ---------------------------------------------------------------------
-- 2. Pedidos: fecha de cada etapa y bitácora de estatus
--    Al entrar a una etapa se guarda la fecha en su columna:
--      POR_VALIDAR -> fecha_por_validar   EN_PROCESO -> fecha_en_proceso
--      EN_ENVIO    -> fecha_en_envio      ENTREGADO  -> fecha_entrega_real
--      CANCELADO   -> fecha_cancelacion   (PENDIENTE usa fecha_realizacion)
--    Si un anticipo se rechaza y se vuelve a enviar, fecha_por_validar guarda el último envío;
--    pedido_historial conserva todos los pasos. Las fechas que ya manda el backend se respetan.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tg_pedidos_fechas_etapa() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.estatus IS NOT DISTINCT FROM OLD.estatus THEN
        RETURN NEW;
    END IF;
    CASE NEW.estatus
        WHEN 'POR_VALIDAR' THEN NEW.fecha_por_validar := now();
        WHEN 'EN_PROCESO'  THEN NEW.fecha_en_proceso  := now();
        WHEN 'EN_ENVIO'    THEN NEW.fecha_en_envio    := now();
        WHEN 'ENTREGADO'   THEN NEW.fecha_entrega_real := COALESCE(NEW.fecha_entrega_real, now());
        WHEN 'CANCELADO'   THEN NEW.fecha_cancelacion  := COALESCE(NEW.fecha_cancelacion, now());
        ELSE NULL;
    END CASE;
    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_pedidos_fechas_etapa ON pedidos;
CREATE TRIGGER trg_pedidos_fechas_etapa
    BEFORE INSERT OR UPDATE OF estatus ON pedidos
    FOR EACH ROW EXECUTE FUNCTION tg_pedidos_fechas_etapa();

-- Un pedido que se crea ya ENTREGADO solo puede ser una venta directa: se marca MOSTRADOR y
-- entrega en el local, aunque quien lo inserta no indique el canal.
CREATE OR REPLACE FUNCTION tg_pedidos_venta_directa() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.estatus = 'ENTREGADO' THEN
        NEW.canal := 'MOSTRADOR';
        NEW.tipo_entrega := 'EN_LOCAL';
    END IF;
    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_pedidos_venta_directa ON pedidos;
CREATE TRIGGER trg_pedidos_venta_directa
    BEFORE INSERT ON pedidos
    FOR EACH ROW EXECUTE FUNCTION tg_pedidos_venta_directa();

-- SECURITY DEFINER: el usuario del backend solo puede LEER la bitácora; el trigger escribe
-- con los permisos del dueño de la función.
CREATE OR REPLACE FUNCTION tg_pedidos_historial() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO pedido_historial (pedido_id, estatus_anterior, estatus_nuevo)
        VALUES (NEW.id_pedido, NULL, NEW.estatus);
    ELSIF NEW.estatus IS DISTINCT FROM OLD.estatus THEN
        INSERT INTO pedido_historial (pedido_id, estatus_anterior, estatus_nuevo)
        VALUES (NEW.id_pedido, OLD.estatus, NEW.estatus);
    END IF;
    RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS trg_pedidos_historial ON pedidos;
CREATE TRIGGER trg_pedidos_historial
    AFTER INSERT OR UPDATE OF estatus ON pedidos
    FOR EACH ROW EXECUTE FUNCTION tg_pedidos_historial();

-- Un pedido no regresa de un estado final (ENTREGADO o CANCELADO)
CREATE OR REPLACE FUNCTION tg_pedidos_estado_final() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.estatus IN ('ENTREGADO', 'CANCELADO') AND NEW.estatus IS DISTINCT FROM OLD.estatus THEN
        RAISE EXCEPTION 'El pedido ya está % y no puede cambiar de estatus', LOWER(OLD.estatus)
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_pedidos_estado_final ON pedidos;
CREATE TRIGGER trg_pedidos_estado_final
    BEFORE UPDATE OF estatus ON pedidos
    FOR EACH ROW EXECUTE FUNCTION tg_pedidos_estado_final();

-- ---------------------------------------------------------------------
-- 3. Lotes: cantidad_inicial
--    Al registrar un lote es igual a su stock. Si después se ajusta el stock a mano por
--    encima de la inicial, la inicial sube con él (la barra nunca pasa de 100 %).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tg_stock_cantidad_inicial() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        NEW.cantidad_inicial := COALESCE(NEW.cantidad_inicial, NEW.stock);
    END IF;
    IF NEW.stock > NEW.cantidad_inicial THEN
        NEW.cantidad_inicial := NEW.stock;
    END IF;
    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_stock_cantidad_inicial ON stock;
CREATE TRIGGER trg_stock_cantidad_inicial
    BEFORE INSERT OR UPDATE OF stock, cantidad_inicial ON stock
    FOR EACH ROW EXECUTE FUNCTION tg_stock_cantidad_inicial();

-- ---------------------------------------------------------------------
-- 4. Pagos según el canal del pedido
--    MOSTRADOR: sin ANTICIPO; su pago FINAL nace CONFIRMADO (venta directa, un solo cobro).
--    EN_LINEA / MANUAL: ANTICIPO por transferencia (lo exige el CHECK de la tabla) y FINAL en
--    efectivo, transferencia o tarjeta al entregar.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tg_pagos_segun_canal() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_canal VARCHAR(10);
BEGIN
    SELECT canal INTO v_canal FROM pedidos WHERE id_pedido = NEW.pedido_id;
    IF v_canal = 'MOSTRADOR' THEN
        IF NEW.tipo = 'ANTICIPO' THEN
            RAISE EXCEPTION 'Una venta de mostrador no lleva anticipo: se cobra en un solo pago'
                USING ERRCODE = 'check_violation';
        END IF;
        IF TG_OP = 'INSERT' AND NEW.estado <> 'CONFIRMADO' THEN
            RAISE EXCEPTION 'El pago de una venta de mostrador se registra ya cobrado (CONFIRMADO)'
                USING ERRCODE = 'check_violation';
        END IF;
    END IF;
    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_pagos_segun_canal ON pagos;
CREATE TRIGGER trg_pagos_segun_canal
    BEFORE INSERT OR UPDATE OF tipo, estado, pedido_id ON pagos
    FOR EACH ROW EXECUTE FUNCTION tg_pagos_segun_canal();

-- ---------------------------------------------------------------------
-- 5. Coherencia de las líneas: el producto debe ser del distribuidor del pedido y el lote
--    asignado debe ser de ese producto (evita mezclar catálogos por error del backend).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tg_detalle_pedidos_producto() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pedidos p JOIN productos pr ON pr.id_distribuidor = p.distribuidor_id
        WHERE p.id_pedido = NEW.pedido_id AND pr.id_producto = NEW.producto_id
    ) THEN
        RAISE EXCEPTION 'El producto no pertenece al distribuidor del pedido'
            USING ERRCODE = 'foreign_key_violation';
    END IF;
    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_detalle_pedidos_producto ON detalle_pedidos;
CREATE TRIGGER trg_detalle_pedidos_producto
    BEFORE INSERT OR UPDATE OF pedido_id, producto_id ON detalle_pedidos
    FOR EACH ROW EXECUTE FUNCTION tg_detalle_pedidos_producto();

CREATE OR REPLACE FUNCTION tg_detalle_pedido_lotes_lote() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM productos_stock
        WHERE stock_id = NEW.stock_id AND id_producto = NEW.producto_id
    ) THEN
        RAISE EXCEPTION 'El lote asignado no es del producto de la línea'
            USING ERRCODE = 'foreign_key_violation';
    END IF;
    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_detalle_pedido_lotes_lote ON detalle_pedido_lotes;
CREATE TRIGGER trg_detalle_pedido_lotes_lote
    BEFORE INSERT OR UPDATE OF producto_id, stock_id ON detalle_pedido_lotes
    FOR EACH ROW EXECUTE FUNCTION tg_detalle_pedido_lotes_lote();
