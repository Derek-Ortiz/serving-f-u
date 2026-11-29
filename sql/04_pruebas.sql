-- =====================================================================
-- Serving for you · Base de datos definitiva
-- 04_pruebas.sql: comprueba las reglas del esquema. Todo corre en una transacción que se
-- revierte al final: no deja datos. Falla (código de salida <> 0) si alguna regla no se cumple.
--   psql -d serving -v ON_ERROR_STOP=1 -f 04_pruebas.sql
-- =====================================================================
\set ON_ERROR_STOP on
BEGIN;

CREATE FUNCTION pg_temp.ok(cond BOOLEAN, msg TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    IF cond IS NOT TRUE THEN RAISE EXCEPTION 'FALLO: %', msg; END IF;
END $$;

-- Ejecuta una sentencia que DEBE fallar
CREATE FUNCTION pg_temp.debe_fallar(sql TEXT, msg TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE sql;
    EXCEPTION WHEN OTHERS THEN
        RETURN;
    END;
    RAISE EXCEPTION 'FALLO (se esperaba un error): %', msg;
END $$;

DO $$
DECLARE
    d   UUID := 'd0000000-0000-0000-0000-000000000001';
    d2  UUID := 'd0000000-0000-0000-0000-000000000002';
    c   UUID := 'c0000000-0000-0000-0000-000000000001';
    p   UUID := 'a0000000-0000-0000-0000-000000000001';
    p2  UUID := 'a0000000-0000-0000-0000-000000000002';
    s1  UUID := '50000000-0000-0000-0000-000000000001';
    s2  UUID := '50000000-0000-0000-0000-000000000002';
    ped UUID;  mos UUID;  ini INT;  n INT;
BEGIN
    -------------------------------------------------------------- usuarios
    INSERT INTO distribuidores (id_distribuidor, nombre_marca, nombre_encargado, correo, contrasena,
                                telefono, direccion_local, terminos_condiciones, banco, titular, clabe)
    VALUES (d, 'Dulce A', 'Ana López', 'ana@dulce.com', 'hash', '9611111111', 'Calle 1', TRUE,
            'BBVA', 'Ana López', '012345678901234567'),
           (d2, 'Dulce B', 'Beto Ruiz', 'beto@dulce.com', 'hash', '9622222222', 'Calle 2', TRUE,
            NULL, NULL, NULL);
    INSERT INTO clientes (id_cliente, nombre, nombre_encargado, correo, contrasena, telefono,
                          direccion_predeterminada)
    VALUES (c, 'Café Central', 'Carla Díaz', 'carla@cafe.com', 'hash', '9633333333', 'Av. Central 10');

    PERFORM pg_temp.debe_fallar($q$INSERT INTO clientes (nombre, correo, contrasena, telefono)
        VALUES ('X', 'Mayus@Cafe.com', 'h', '9600000000')$q$, 'correo con mayúsculas');
    PERFORM pg_temp.debe_fallar($q$INSERT INTO clientes (nombre, correo, contrasena, telefono)
        VALUES ('X', 'sin-arroba', 'h', '9600000000')$q$, 'correo inválido');
    PERFORM pg_temp.debe_fallar($q$UPDATE distribuidores SET banco = NULL WHERE correo = 'ana@dulce.com'$q$,
        'datos bancarios incompletos');

    -------------------------------------------------------------- catálogo y lotes
    INSERT INTO productos (id_producto, id_distribuidor, nombre, imagen_url, unidad_medida, tamano,
                           precio_unitario, codigo_generado, categoria)
    VALUES (p,  d, 'Pastel de chocolate', 'https://x/p.jpg', 'PZ', 'GRANDE', 350.50, 'PAS-0001', 'Pasteles'),
           (p2, d2, 'Galleta', 'https://x/g.jpg', 'PZ', NULL, 12, 'GAL-0001', 'Galletas');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO productos (id_distribuidor, nombre, imagen_url,
        unidad_medida, tamano, precio_unitario, codigo_generado, categoria)
        VALUES (%L, ' pastel de CHOCOLATE ', 'https://x/p2.jpg', 'PZ', 'GRANDE', 10, 'PAS-0002', 'Pasteles')$q$, d),
        'producto duplicado (mismo nombre, unidad y tamaño)');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE productos SET precio_unitario = 0 WHERE id_producto = %L$q$, p),
        'precio en cero');
    PERFORM pg_temp.ok((SELECT precio_unitario FROM productos WHERE id_producto = p) = 350.50,
        'el precio conserva los centavos exactos');

    INSERT INTO stock (id_stock, stock, caducidad) VALUES (s1, 10, now() + interval '5 days'),
                                                          (s2, 20, now() + interval '9 days');
    INSERT INTO productos_stock (id_producto, stock_id) VALUES (p, s1), (p, s2);
    SELECT cantidad_inicial INTO ini FROM stock WHERE id_stock = s1;
    PERFORM pg_temp.ok(ini = 10, 'cantidad_inicial = stock al registrar el lote');
    UPDATE stock SET stock = 4 WHERE id_stock = s1;
    PERFORM pg_temp.ok((SELECT cantidad_inicial FROM stock WHERE id_stock = s1) = 10,
        'la inicial no cambia al vender');
    UPDATE stock SET stock = 15 WHERE id_stock = s1;
    PERFORM pg_temp.ok((SELECT cantidad_inicial FROM stock WHERE id_stock = s1) = 15,
        'un ajuste por encima de la inicial la sube');
    UPDATE stock SET stock = -3 WHERE id_stock = s1;
    PERFORM pg_temp.ok((SELECT stock FROM stock WHERE id_stock = s1) = -3,
        'se puede vender sin stock (el lote queda en negativo)');
    PERFORM pg_temp.ok((SELECT cantidad_inicial FROM stock WHERE id_stock = s1) = 15,
        'vender sin stock no cambia la inicial');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO stock (stock, caducidad) VALUES (0, now())$q$),
        'un lote nuevo se registra con al menos una unidad');
    UPDATE stock SET stock = 10 WHERE id_stock = s1;
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO productos_stock (id_producto, stock_id)
        VALUES (%L, %L)$q$, p2, s1), 'un lote ligado a dos productos');

    -------------------------------------------------------------- pedido EN LÍNEA (anticipo + saldo)
    INSERT INTO pedidos (cliente_id, distribuidor_id, direccion_entrega)
    VALUES (c, d, 'Av. Central 10') RETURNING id_pedido INTO ped;
    PERFORM pg_temp.ok((SELECT canal FROM pedidos WHERE id_pedido = ped) = 'EN_LINEA', 'canal por defecto');
    INSERT INTO detalle_pedidos (pedido_id, producto_id, cantidad, precio_unitario) VALUES (ped, p, 3, 350.50);
    PERFORM pg_temp.ok((SELECT subtotal FROM detalle_pedidos WHERE pedido_id = ped) = 1051.50,
        'subtotal calculado');
    INSERT INTO detalle_pedido_lotes (pedido_id, producto_id, stock_id, cantidad) VALUES (ped, p, s1, 3);
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO detalle_pedidos (pedido_id, producto_id, cantidad,
        precio_unitario) VALUES (%L, %L, 1, 12)$q$, ped, p2), 'producto de otro distribuidor en el pedido');

    INSERT INTO pagos (pedido_id, tipo, monto, referencia) VALUES (ped, 'ANTICIPO', 525.75, 'SFY-1-A'),
                                                                  (ped, 'FINAL',    525.75, 'SFY-1-F');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pagos (pedido_id, tipo, monto, referencia, metodo)
        VALUES (%L, 'ANTICIPO', 1, 'X', 'TARJETA')$q$, ped), 'anticipo con tarjeta');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pagos SET estado = 'POR_VALIDAR'
        WHERE pedido_id = %L AND tipo = 'ANTICIPO'$q$, ped), 'transferencia en revisión sin comprobante');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pagos SET estado = 'RECHAZADO', fecha_validacion = now()
        WHERE pedido_id = %L AND tipo = 'ANTICIPO'$q$, ped), 'rechazo sin motivo');

    UPDATE pagos SET estado = 'POR_VALIDAR', comprobante_url = 'https://x/comp.png', fecha_comprobante = now()
    WHERE pedido_id = ped AND tipo = 'ANTICIPO';
    UPDATE pedidos SET estatus = 'POR_VALIDAR' WHERE id_pedido = ped;
    PERFORM pg_temp.ok((SELECT fecha_por_validar FROM pedidos WHERE id_pedido = ped) IS NOT NULL,
        'fecha_por_validar se registra al enviar el comprobante');
    UPDATE pagos SET estado = 'CONFIRMADO', fecha_validacion = now() WHERE pedido_id = ped AND tipo = 'ANTICIPO';
    UPDATE pedidos SET estatus = 'EN_PROCESO', fecha_entrega_estimada = now() + interval '2 days'
    WHERE id_pedido = ped;
    PERFORM pg_temp.ok((SELECT fecha_en_proceso FROM pedidos WHERE id_pedido = ped) IS NOT NULL,
        'fecha_en_proceso se registra al confirmar el anticipo');
    UPDATE pedidos SET estatus = 'EN_ENVIO' WHERE id_pedido = ped;
    PERFORM pg_temp.ok((SELECT fecha_en_envio FROM pedidos WHERE id_pedido = ped) IS NOT NULL,
        'fecha_en_envio se registra al salir a ruta');
    UPDATE pagos SET estado = 'CONFIRMADO', metodo = 'TARJETA', fecha_validacion = now()
    WHERE pedido_id = ped AND tipo = 'FINAL';
    UPDATE pedidos SET estatus = 'ENTREGADO' WHERE id_pedido = ped;
    PERFORM pg_temp.ok((SELECT fecha_entrega_real FROM pedidos WHERE id_pedido = ped) IS NOT NULL,
        'fecha_entrega_real se registra al entregar');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pedidos SET estatus = 'EN_ENVIO' WHERE id_pedido = %L$q$, ped),
        'un pedido entregado no regresa');
    SELECT count(*) INTO n FROM pedido_historial WHERE pedido_id = ped;
    PERFORM pg_temp.ok(n = 5, format('bitácora: creación + 4 cambios (hay %s)', n));
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pedidos SET fecha_en_proceso = NULL WHERE id_pedido = %L$q$, ped),
        'un pedido entregado sin fecha de preparación');

    -------------------------------------------------------------- venta de MOSTRADOR (sin cuenta)
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedidos (distribuidor_id, direccion_entrega)
        VALUES (%L, 'x')$q$, d), 'pedido en línea sin cliente');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedidos (canal, distribuidor_id, tipo_entrega)
        VALUES ('MOSTRADOR', %L, 'EN_LOCAL')$q$, d), 'venta de mostrador que no nace entregada');

    INSERT INTO pedidos (canal, distribuidor_id, nombre_comprador, tipo_entrega, estatus,
                         fecha_entrega_estimada, fecha_entrega_real)
    VALUES ('MOSTRADOR', d, 'Juan (sin cuenta)', 'EN_LOCAL', 'ENTREGADO', now(), now())
    RETURNING id_pedido INTO mos;
    INSERT INTO detalle_pedidos (pedido_id, producto_id, cantidad, precio_unitario) VALUES (mos, p, 2, 350.50);
    INSERT INTO detalle_pedido_lotes (pedido_id, producto_id, stock_id, cantidad) VALUES (mos, p, s1, 2);
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pagos (pedido_id, tipo, monto, referencia, estado,
        comprobante_url, fecha_comprobante, fecha_validacion)
        VALUES (%L, 'ANTICIPO', 1, 'X', 'CONFIRMADO', 'https://x/c.pdf', now(), now())$q$, mos),
        'anticipo en venta de mostrador');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pagos (pedido_id, tipo, monto, referencia, metodo)
        VALUES (%L, 'FINAL', 701, 'X', 'EFECTIVO')$q$, mos), 'pago de mostrador que no nace cobrado');
    INSERT INTO pagos (pedido_id, tipo, monto, referencia, metodo, estado, fecha_validacion)
    VALUES (mos, 'FINAL', 701.00, 'SFY-2-F', 'TARJETA', 'CONFIRMADO', now());
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pagos (pedido_id, tipo, monto, referencia)
        VALUES (%L, 'FINAL', 1, 'X')$q$, mos), 'segundo pago en la misma venta');

    -- Creado ya ENTREGADO sin indicar canal (como lo hace hoy el backend): se clasifica solo
    INSERT INTO pedidos (cliente_id, distribuidor_id, direccion_entrega, estatus,
                         fecha_entrega_estimada, fecha_entrega_real)
    VALUES (c, d, 'Venta en mostrador', 'ENTREGADO', now(), now()) RETURNING id_pedido INTO ped;
    PERFORM pg_temp.ok((SELECT canal = 'MOSTRADOR' AND tipo_entrega = 'EN_LOCAL' FROM pedidos
        WHERE id_pedido = ped), 'un pedido creado ya entregado se marca como venta de mostrador');

    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedidos (canal, cliente_id, distribuidor_id, tipo_entrega)
        VALUES ('MANUAL', %L, %L, 'EN_LOCAL')$q$, c, d), 'el canal MANUAL ya no existe');

    -------------------------------------------------------------- cancelación y reembolso
    INSERT INTO pedidos (canal, cliente_id, distribuidor_id, tipo_entrega)
    VALUES ('EN_LINEA', c, d, 'EN_LOCAL') RETURNING id_pedido INTO ped;
    INSERT INTO pagos (pedido_id, tipo, monto, referencia, estado, comprobante_url, fecha_comprobante,
                       fecha_validacion)
    VALUES (ped, 'ANTICIPO', 100, 'SFY-3-A', 'CONFIRMADO', 'https://x/a.jpg', now(), now());
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pedidos SET estatus = 'CANCELADO', cancelado_por = 'PROVEEDOR',
        fecha_cancelacion = now() WHERE id_pedido = %L$q$, ped), 'el distribuidor cancela sin motivo');
    UPDATE pedidos SET estatus = 'CANCELADO', cancelado_por = 'CLIENTE' WHERE id_pedido = ped;
    PERFORM pg_temp.ok((SELECT fecha_cancelacion FROM pedidos WHERE id_pedido = ped) IS NOT NULL,
        'fecha_cancelacion se registra al cancelar');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pagos SET fecha_reembolso = now() WHERE pedido_id = %L$q$, ped),
        'reembolso sin comprobante');
    UPDATE pagos SET fecha_reembolso = now(), comprobante_reembolso_url = 'https://x/r.pdf' WHERE pedido_id = ped;

    PERFORM pg_temp.ok((SELECT fecha_actualizacion FROM pagos WHERE pedido_id = ped) IS NOT NULL,
        'fecha_actualizacion presente');
    RAISE NOTICE 'TODAS LAS PRUEBAS PASARON';
END $$;

ROLLBACK;
