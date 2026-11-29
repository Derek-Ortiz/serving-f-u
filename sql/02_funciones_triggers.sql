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
-- 2. Pedidos: clasificación, bitácora de estatus y estados finales
--    La fecha de cada etapa ya no es una columna de pedidos: sale de pedido_historial
--    (ver la vista v_pedidos). Se quita el trigger que llenaba esas columnas.
-- ---------------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_pedidos_fechas_etapa ON pedidos;
DROP FUNCTION IF EXISTS tg_pedidos_fechas_etapa();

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
--    EN_LINEA: ANTICIPO por transferencia (lo exige el CHECK de la tabla) y FINAL en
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

-- ---------------------------------------------------------------------
-- 6. Subtipos del pedido: que exista el que corresponde
--    Las llaves compuestas ya impiden ligar un subtipo al caso equivocado. Aquí se revisa lo
--    contrario (que no falte), al CONFIRMAR la transacción: así el pedido y sus subtipos se
--    insertan en el orden que sea.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION validar_pedido(p_id UUID) RETURNS VOID
LANGUAGE plpgsql AS $$
DECLARE
    r pedidos%ROWTYPE;
    compradores INT;
BEGIN
    SELECT * INTO r FROM pedidos WHERE id_pedido = p_id;
    IF NOT FOUND THEN
        RETURN;
    END IF;
    SELECT (SELECT count(*) FROM pedido_cliente WHERE pedido_id = p_id)
         + (SELECT count(*) FROM pedido_sin_cuenta WHERE pedido_id = p_id) INTO compradores;
    IF compradores <> 1 THEN
        RAISE EXCEPTION 'El pedido % debe tener exactamente un comprador (con o sin cuenta)', p_id
            USING ERRCODE = 'check_violation';
    END IF;
    IF r.tipo_entrega = 'DOMICILIO'
       AND NOT EXISTS (SELECT 1 FROM pedido_entrega_domicilio WHERE pedido_id = p_id) THEN
        RAISE EXCEPTION 'El pedido % es a domicilio y no tiene dirección', p_id
            USING ERRCODE = 'check_violation';
    END IF;
    IF r.canal = 'EN_LINEA' AND r.estatus IN ('EN_PROCESO', 'EN_ENVIO', 'ENTREGADO')
       AND NOT EXISTS (SELECT 1 FROM pedido_programacion WHERE pedido_id = p_id) THEN
        RAISE EXCEPTION 'El pedido % está % sin fecha estimada de entrega', p_id, LOWER(r.estatus)
            USING ERRCODE = 'check_violation';
    END IF;
    IF EXISTS (SELECT 1 FROM pedido_programacion
               WHERE pedido_id = p_id AND fecha_estimada < r.fecha_realizacion) THEN
        RAISE EXCEPTION 'La fecha estimada del pedido % es anterior a su creación', p_id
            USING ERRCODE = 'check_violation';
    END IF;
    IF r.estatus = 'CANCELADO'
       AND NOT EXISTS (SELECT 1 FROM pedido_cancelacion WHERE pedido_id = p_id) THEN
        RAISE EXCEPTION 'El pedido % está cancelado sin indicar quién lo canceló', p_id
            USING ERRCODE = 'check_violation';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION tg_validar_pedido() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF TG_TABLE_NAME = 'pedidos' THEN
        PERFORM validar_pedido(NEW.id_pedido);
    ELSIF TG_OP = 'DELETE' THEN
        PERFORM validar_pedido(OLD.pedido_id);
    ELSE
        PERFORM validar_pedido(NEW.pedido_id);
        IF TG_OP = 'UPDATE' AND OLD.pedido_id IS DISTINCT FROM NEW.pedido_id THEN
            PERFORM validar_pedido(OLD.pedido_id);
        END IF;
    END IF;
    RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS trg_pedidos_validar ON pedidos;
CREATE CONSTRAINT TRIGGER trg_pedidos_validar
    AFTER INSERT OR UPDATE ON pedidos
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION tg_validar_pedido();

DO $$
DECLARE
    t TEXT;
BEGIN
    FOREACH t IN ARRAY ARRAY['pedido_cliente', 'pedido_sin_cuenta', 'pedido_entrega_domicilio',
                             'pedido_programacion', 'pedido_cancelacion'] LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS trg_%s_validar ON %I', t, t);
        EXECUTE format('CREATE CONSTRAINT TRIGGER trg_%s_validar
                            AFTER INSERT OR UPDATE OR DELETE ON %I
                            DEFERRABLE INITIALLY DEFERRED
                            FOR EACH ROW EXECUTE FUNCTION tg_validar_pedido()', t, t);
    END LOOP;
END $$;

-- ---------------------------------------------------------------------
-- 7. Vista v_pedidos: el pedido completo en una fila
--    Junta la fila base, sus subtipos y la fecha de cada etapa (de pedido_historial).
--    También se puede escribir en ella: los triggers INSTEAD OF reparten cada INSERT/UPDATE
--    entre las tablas. Así el backend sigue trabajando con "un pedido = una fila".
--    direccion_entrega nunca es nula en la vista: sin dirección muestra un texto
--    ("Recoge en el local" o "Venta en mostrador").
--    Las columnas fecha_* de etapa son de solo lectura: lo que se escriba en ellas se ignora.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW v_pedidos AS
SELECT
    p.id_pedido,
    p.canal,
    (SELECT pc.cliente_id FROM pedido_cliente pc WHERE pc.pedido_id = p.id_pedido)       AS cliente_id,
    (SELECT sc.nombre FROM pedido_sin_cuenta sc WHERE sc.pedido_id = p.id_pedido)        AS nombre_comprador,
    p.distribuidor_id,
    p.estatus,
    p.tipo_entrega,
    COALESCE((SELECT e.direccion FROM pedido_entrega_domicilio e WHERE e.pedido_id = p.id_pedido),
             CASE p.canal WHEN 'MOSTRADOR' THEN 'Venta en mostrador' ELSE 'Recoge en el local' END)
                                                                                         AS direccion_entrega,
    (SELECT pr.fecha_estimada FROM pedido_programacion pr WHERE pr.pedido_id = p.id_pedido) AS fecha_entrega_estimada,
    p.fecha_realizacion,
    (SELECT max(h.fecha) FROM pedido_historial h
      WHERE h.pedido_id = p.id_pedido AND h.estatus_nuevo = 'POR_VALIDAR')               AS fecha_por_validar,
    (SELECT max(h.fecha) FROM pedido_historial h
      WHERE h.pedido_id = p.id_pedido AND h.estatus_nuevo = 'EN_PROCESO')                AS fecha_en_proceso,
    (SELECT max(h.fecha) FROM pedido_historial h
      WHERE h.pedido_id = p.id_pedido AND h.estatus_nuevo = 'EN_ENVIO')                  AS fecha_en_envio,
    (SELECT max(h.fecha) FROM pedido_historial h
      WHERE h.pedido_id = p.id_pedido AND h.estatus_nuevo = 'ENTREGADO')                 AS fecha_entrega_real,
    (SELECT max(h.fecha) FROM pedido_historial h
      WHERE h.pedido_id = p.id_pedido AND h.estatus_nuevo = 'CANCELADO')                 AS fecha_cancelacion,
    (SELECT c.cancelado_por FROM pedido_cancelacion c WHERE c.pedido_id = p.id_pedido)   AS cancelado_por,
    (SELECT c.motivo FROM pedido_cancelacion c WHERE c.pedido_id = p.id_pedido)          AS motivo_cancelacion,
    p.fecha_actualizacion
FROM pedidos p;

COMMENT ON VIEW v_pedidos IS 'Pedido completo en una fila (base + subtipos + fechas de etapa). Admite INSERT y UPDATE.';

CREATE OR REPLACE FUNCTION tg_v_pedidos_insertar() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v pedidos%ROWTYPE;
BEGIN
    INSERT INTO pedidos (id_pedido, canal, distribuidor_id, estatus, tipo_entrega, fecha_realizacion)
    VALUES (COALESCE(NEW.id_pedido, gen_random_uuid()), COALESCE(NEW.canal, 'EN_LINEA'),
            NEW.distribuidor_id, COALESCE(NEW.estatus, 'PENDIENTE'),
            COALESCE(NEW.tipo_entrega, 'DOMICILIO'), COALESCE(NEW.fecha_realizacion, CURRENT_TIMESTAMP))
    RETURNING * INTO v;   -- ya con la clasificación de tg_pedidos_venta_directa

    IF NEW.cliente_id IS NOT NULL THEN
        INSERT INTO pedido_cliente (pedido_id, cliente_id) VALUES (v.id_pedido, NEW.cliente_id);
    ELSIF v.canal = 'MOSTRADOR' THEN
        INSERT INTO pedido_sin_cuenta (pedido_id, nombre)
        VALUES (v.id_pedido, COALESCE(NULLIF(TRIM(NEW.nombre_comprador), ''), 'Público general'));
    END IF;
    IF v.tipo_entrega = 'DOMICILIO' THEN
        INSERT INTO pedido_entrega_domicilio (pedido_id, direccion) VALUES (v.id_pedido, NEW.direccion_entrega);
    END IF;
    IF v.canal = 'EN_LINEA' AND NEW.fecha_entrega_estimada IS NOT NULL THEN
        INSERT INTO pedido_programacion (pedido_id, fecha_estimada)
        VALUES (v.id_pedido, NEW.fecha_entrega_estimada);
    END IF;
    IF v.estatus = 'CANCELADO' THEN
        INSERT INTO pedido_cancelacion (pedido_id, cancelado_por, motivo)
        VALUES (v.id_pedido, NEW.cancelado_por, NULLIF(TRIM(NEW.motivo_cancelacion), ''));
    END IF;

    SELECT * INTO NEW FROM v_pedidos WHERE id_pedido = v.id_pedido;
    RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION tg_v_pedidos_actualizar() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.id_pedido IS DISTINCT FROM OLD.id_pedido THEN
        RAISE EXCEPTION 'El id de un pedido no cambia' USING ERRCODE = 'check_violation';
    END IF;

    UPDATE pedidos
       SET canal = NEW.canal, distribuidor_id = NEW.distribuidor_id,
           tipo_entrega = NEW.tipo_entrega, fecha_realizacion = NEW.fecha_realizacion
     WHERE id_pedido = OLD.id_pedido
       AND (canal, distribuidor_id, tipo_entrega, fecha_realizacion)
           IS DISTINCT FROM (NEW.canal, NEW.distribuidor_id, NEW.tipo_entrega, NEW.fecha_realizacion);

    -- Comprador
    IF NEW.cliente_id IS DISTINCT FROM OLD.cliente_id THEN
        IF NEW.cliente_id IS NULL THEN
            DELETE FROM pedido_cliente WHERE pedido_id = OLD.id_pedido;
        ELSE
            INSERT INTO pedido_cliente (pedido_id, cliente_id) VALUES (OLD.id_pedido, NEW.cliente_id)
            ON CONFLICT (pedido_id) DO UPDATE SET cliente_id = EXCLUDED.cliente_id;
            DELETE FROM pedido_sin_cuenta WHERE pedido_id = OLD.id_pedido;
        END IF;
    END IF;
    IF NEW.nombre_comprador IS DISTINCT FROM OLD.nombre_comprador AND NEW.nombre_comprador IS NOT NULL THEN
        INSERT INTO pedido_sin_cuenta (pedido_id, nombre) VALUES (OLD.id_pedido, NEW.nombre_comprador)
        ON CONFLICT (pedido_id) DO UPDATE SET nombre = EXCLUDED.nombre;
    END IF;

    -- Entrega
    IF NEW.tipo_entrega = 'DOMICILIO' THEN
        IF NEW.direccion_entrega IS DISTINCT FROM OLD.direccion_entrega
           OR NEW.tipo_entrega IS DISTINCT FROM OLD.tipo_entrega THEN
            INSERT INTO pedido_entrega_domicilio (pedido_id, direccion)
            VALUES (OLD.id_pedido, NEW.direccion_entrega)
            ON CONFLICT (pedido_id) DO UPDATE SET direccion = EXCLUDED.direccion;
        END IF;
    ELSE
        DELETE FROM pedido_entrega_domicilio WHERE pedido_id = OLD.id_pedido;
    END IF;

    -- Programación
    IF NEW.fecha_entrega_estimada IS DISTINCT FROM OLD.fecha_entrega_estimada THEN
        IF NEW.fecha_entrega_estimada IS NULL THEN
            DELETE FROM pedido_programacion WHERE pedido_id = OLD.id_pedido;
        ELSIF NEW.canal = 'EN_LINEA' THEN
            INSERT INTO pedido_programacion (pedido_id, fecha_estimada)
            VALUES (OLD.id_pedido, NEW.fecha_entrega_estimada)
            ON CONFLICT (pedido_id) DO UPDATE SET fecha_estimada = EXCLUDED.fecha_estimada;
        END IF;
    END IF;

    -- Cancelación
    IF NEW.estatus = 'CANCELADO'
       AND (OLD.estatus <> 'CANCELADO'
            OR (NEW.cancelado_por, NEW.motivo_cancelacion)
               IS DISTINCT FROM (OLD.cancelado_por, OLD.motivo_cancelacion)) THEN
        INSERT INTO pedido_cancelacion (pedido_id, cancelado_por, motivo)
        VALUES (OLD.id_pedido, NEW.cancelado_por, NULLIF(TRIM(NEW.motivo_cancelacion), ''))
        ON CONFLICT (pedido_id) DO UPDATE SET cancelado_por = EXCLUDED.cancelado_por,
                                              motivo = EXCLUDED.motivo;
    END IF;

    -- Estatus al final: dispara la bitácora y las reglas de estados finales
    IF NEW.estatus IS DISTINCT FROM OLD.estatus THEN
        UPDATE pedidos SET estatus = NEW.estatus WHERE id_pedido = OLD.id_pedido;
    END IF;

    SELECT * INTO NEW FROM v_pedidos WHERE id_pedido = OLD.id_pedido;
    RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_v_pedidos_insertar ON v_pedidos;
CREATE TRIGGER trg_v_pedidos_insertar
    INSTEAD OF INSERT ON v_pedidos
    FOR EACH ROW EXECUTE FUNCTION tg_v_pedidos_insertar();

DROP TRIGGER IF EXISTS trg_v_pedidos_actualizar ON v_pedidos;
CREATE TRIGGER trg_v_pedidos_actualizar
    INSTEAD OF UPDATE ON v_pedidos
    FOR EACH ROW EXECUTE FUNCTION tg_v_pedidos_actualizar();
