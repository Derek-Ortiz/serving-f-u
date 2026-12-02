\set ON_ERROR_STOP on
BEGIN;

CREATE FUNCTION pg_temp.ok(cond BOOLEAN, msg TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    IF cond IS NOT TRUE THEN RAISE EXCEPTION 'FALLO: %', msg; END IF;
END $$;

CREATE FUNCTION pg_temp.debe_fallar(sql TEXT, msg TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE sql;
        SET CONSTRAINTS ALL IMMEDIATE;
    EXCEPTION WHEN OTHERS THEN
        SET CONSTRAINTS ALL DEFERRED;
        RETURN;
    END;
    SET CONSTRAINTS ALL DEFERRED;
    RAISE EXCEPTION 'FALLO (se esperaba un error): %', msg;
END $$;

CREATE FUNCTION pg_temp.verificar(msg TEXT) RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'FALLO: % (%)', msg, SQLERRM;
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
    PERFORM pg_temp.ok((SELECT imagen_url IS NULL FROM clientes WHERE id_cliente = c), 'imagen de cliente opcional');
    UPDATE clientes SET imagen_url = 'https://x/cafe.png' WHERE id_cliente = c;
    UPDATE distribuidores SET imagen_url = 'https://x/logo.png' WHERE id_distribuidor = d;
    PERFORM pg_temp.debe_fallar($q$UPDATE clientes SET imagen_url = '  ' WHERE correo = 'carla@cafe.com'$q$,
        'imagen de cliente vacía');
    PERFORM pg_temp.debe_fallar($q$UPDATE distribuidores SET imagen_url = '' WHERE correo = 'ana@dulce.com'$q$,
        'imagen de distribuidor vacía');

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

    INSERT INTO pedidos (distribuidor_id) VALUES (d) RETURNING id_pedido INTO ped;
    INSERT INTO pedido_cliente (pedido_id, cliente_id) VALUES (ped, c);
    INSERT INTO pedido_entrega_domicilio (pedido_id, direccion) VALUES (ped, 'Av. Central 10');
    PERFORM pg_temp.verificar('pedido en línea completo');
    PERFORM pg_temp.ok((SELECT canal = 'EN_LINEA' AND tipo_entrega = 'DOMICILIO' FROM pedidos
        WHERE id_pedido = ped), 'canal y tipo de entrega por defecto');
    INSERT INTO detalle_pedidos (pedido_id, producto_id, cantidad, precio_unitario) VALUES (ped, p, 3, 350.50);
    PERFORM pg_temp.ok((SELECT subtotal FROM detalle_pedidos WHERE pedido_id = ped) = 1051.50,
        'subtotal calculado');
    INSERT INTO detalle_pedido_lotes (pedido_id, producto_id, stock_id, cantidad) VALUES (ped, p, s1, 3);
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO detalle_pedidos (pedido_id, producto_id, cantidad,
        precio_unitario) VALUES (%L, %L, 1, 12)$q$, ped, p2), 'producto de otro distribuidor en el pedido');

    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedido_sin_cuenta (pedido_id) VALUES (%L)$q$, ped),
        'comprador sin cuenta en un pedido en línea');
    PERFORM pg_temp.debe_fallar(format($q$DELETE FROM pedido_cliente WHERE pedido_id = %L$q$, ped),
        'pedido sin comprador');
    PERFORM pg_temp.debe_fallar(format($q$DELETE FROM pedido_entrega_domicilio WHERE pedido_id = %L$q$, ped),
        'pedido a domicilio sin dirección');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedido_cancelacion (pedido_id, cancelado_por)
        VALUES (%L, 'CLIENTE')$q$, ped), 'cancelación de un pedido que no está cancelado');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedido_entrega_domicilio (pedido_id, direccion)
        VALUES (%L, '  ')$q$, gen_random_uuid()), 'dirección vacía');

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
    PERFORM pg_temp.ok((SELECT fecha_por_validar FROM v_pedidos WHERE id_pedido = ped) IS NOT NULL,
        'fecha_por_validar sale de la bitácora');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pagos SET estado = 'CONFIRMADO', comprobante_url = 'https://x/f.pdf',
        fecha_comprobante = now(), fecha_validacion = now() WHERE pedido_id = %L AND tipo = 'FINAL'$q$, ped),
        'pago final sin anticipo confirmado');
    UPDATE pagos SET estado = 'CONFIRMADO', fecha_validacion = now() WHERE pedido_id = ped AND tipo = 'ANTICIPO';
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pedidos SET estatus = 'EN_PROCESO' WHERE id_pedido = %L$q$, ped),
        'en preparación sin fecha estimada');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedido_programacion (pedido_id, fecha_estimada)
        VALUES (%L, now() - interval '30 days')$q$, ped), 'fecha estimada anterior a la creación');
    INSERT INTO pedido_programacion (pedido_id, fecha_estimada) VALUES (ped, now() + interval '2 days');
    UPDATE pedidos SET estatus = 'EN_PROCESO' WHERE id_pedido = ped;
    PERFORM pg_temp.verificar('en preparación con fecha estimada');
    PERFORM pg_temp.ok((SELECT fecha_en_proceso FROM v_pedidos WHERE id_pedido = ped) IS NOT NULL,
        'fecha_en_proceso sale de la bitácora');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pagos SET estado = 'CONFIRMADO', metodo = 'EFECTIVO',
        fecha_validacion = now() WHERE pedido_id = %L AND tipo = 'FINAL'$q$, ped),
        'pago final en efectivo antes de salir a ruta');
    UPDATE pedidos SET estatus = 'EN_ENVIO' WHERE id_pedido = ped;
    PERFORM pg_temp.ok((SELECT fecha_en_envio FROM v_pedidos WHERE id_pedido = ped) IS NOT NULL,
        'fecha_en_envio sale de la bitácora');
    UPDATE pagos SET estado = 'CONFIRMADO', metodo = 'TARJETA', fecha_validacion = now()
    WHERE pedido_id = ped AND tipo = 'FINAL';
    UPDATE pedidos SET estatus = 'ENTREGADO' WHERE id_pedido = ped;
    PERFORM pg_temp.ok((SELECT fecha_entrega_real FROM v_pedidos WHERE id_pedido = ped) IS NOT NULL,
        'fecha_entrega_real sale de la bitácora');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pedidos SET estatus = 'EN_ENVIO' WHERE id_pedido = %L$q$, ped),
        'un pedido entregado no regresa');
    PERFORM pg_temp.debe_fallar(format($q$DELETE FROM pedido_programacion WHERE pedido_id = %L$q$, ped),
        'un pedido entregado sin fecha estimada');
    SELECT count(*) INTO n FROM pedido_historial WHERE pedido_id = ped;
    PERFORM pg_temp.ok(n = 5, format('bitácora: creación + 4 cambios (hay %s)', n));

    INSERT INTO pedidos (distribuidor_id) VALUES (d) RETURNING id_pedido INTO ped;
    INSERT INTO pedido_cliente (pedido_id, cliente_id) VALUES (ped, c);
    INSERT INTO pedido_entrega_domicilio (pedido_id, direccion) VALUES (ped, 'Calle Stock 1');
    INSERT INTO pedido_programacion (pedido_id, fecha_estimada) VALUES (ped, now() + interval '1 day');
    INSERT INTO detalle_pedidos (pedido_id, producto_id, cantidad, precio_unitario) VALUES (ped, p, 5, 350.50);
    UPDATE pedidos SET estatus = 'EN_PROCESO' WHERE id_pedido = ped;
    PERFORM pg_temp.verificar('en preparación todavía sin stock asignado');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pedidos SET estatus = 'EN_ENVIO' WHERE id_pedido = %L$q$, ped),
        'sale de preparación sin stock asignado');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pedidos SET estatus = 'ENTREGADO' WHERE id_pedido = %L$q$, ped),
        'se entrega desde preparación sin stock asignado');
    INSERT INTO detalle_pedido_lotes (pedido_id, producto_id, stock_id, cantidad) VALUES (ped, p, s2, 2);
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pedidos SET estatus = 'EN_ENVIO' WHERE id_pedido = %L$q$, ped),
        'sale de preparación con stock incompleto');
    UPDATE detalle_pedido_lotes SET cantidad = 5 WHERE pedido_id = ped;
    UPDATE stock SET stock = -1 WHERE id_stock = s2;
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pedidos SET estatus = 'EN_ENVIO' WHERE id_pedido = %L$q$, ped),
        'sale de preparación con un lote en negativo');
    UPDATE stock SET stock = 15 WHERE id_stock = s2;
    UPDATE pedidos SET estatus = 'EN_ENVIO' WHERE id_pedido = ped;
    PERFORM pg_temp.verificar('sale de preparación con todo su stock');

    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedidos (canal, distribuidor_id, tipo_entrega)
        VALUES ('MOSTRADOR', %L, 'EN_LOCAL')$q$, d), 'venta de mostrador que no nace entregada');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedidos (canal, distribuidor_id, estatus)
        VALUES ('MOSTRADOR', %L, 'CANCELADO')$q$, d), 'venta de mostrador a domicilio');

    INSERT INTO pedidos (canal, distribuidor_id, tipo_entrega, estatus)
    VALUES ('MOSTRADOR', d, 'EN_LOCAL', 'ENTREGADO') RETURNING id_pedido INTO mos;
    INSERT INTO pedido_sin_cuenta (pedido_id, nombre) VALUES (mos, 'Juan (sin cuenta)');
    PERFORM pg_temp.verificar('venta de mostrador sin cuenta');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedido_programacion (pedido_id, fecha_estimada)
        VALUES (%L, now())$q$, mos), 'fecha estimada en una venta de mostrador');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedido_cliente (pedido_id, cliente_id)
        VALUES (%L, %L)$q$, mos, c), 'dos compradores en la misma venta');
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

    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedidos (canal, distribuidor_id)
        VALUES ('MANUAL', %L)$q$, d), 'el canal MANUAL ya no existe');

    INSERT INTO pedidos (distribuidor_id, tipo_entrega) VALUES (d, 'EN_LOCAL') RETURNING id_pedido INTO ped;
    INSERT INTO pedido_cliente (pedido_id, cliente_id) VALUES (ped, c);
    PERFORM pg_temp.verificar('pedido en línea para recoger, sin dirección');
    INSERT INTO pagos (pedido_id, tipo, monto, referencia, estado, comprobante_url, fecha_comprobante,
                       fecha_validacion)
    VALUES (ped, 'ANTICIPO', 100, 'SFY-3-A', 'CONFIRMADO', 'https://x/a.jpg', now(), now());
    INSERT INTO pagos (pedido_id, tipo, monto, referencia) VALUES (ped, 'FINAL', 100, 'SFY-3-F');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pagos SET fecha_reembolso = now(),
        comprobante_reembolso_url = 'https://x/r.pdf' WHERE pedido_id = %L AND tipo = 'ANTICIPO'$q$, ped),
        'reembolso de un pedido que no está cancelado');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pedidos SET estatus = 'CANCELADO' WHERE id_pedido = %L$q$, ped),
        'cancelado sin indicar quién');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO pedido_cancelacion (pedido_id, cancelado_por)
        VALUES (%L, 'PROVEEDOR')$q$, ped), 'el distribuidor cancela sin motivo');
    INSERT INTO pedido_cancelacion (pedido_id, cancelado_por) VALUES (ped, 'CLIENTE');
    UPDATE pedidos SET estatus = 'CANCELADO' WHERE id_pedido = ped;
    PERFORM pg_temp.verificar('cancelación completa');
    PERFORM pg_temp.ok((SELECT fecha_cancelacion FROM v_pedidos WHERE id_pedido = ped) IS NOT NULL,
        'fecha_cancelacion sale de la bitácora');
    PERFORM pg_temp.ok((SELECT estado FROM pagos WHERE pedido_id = ped AND tipo = 'FINAL') = 'ANULADO',
        'al cancelar se anula lo que no se cobró');
    PERFORM pg_temp.ok((SELECT monto FROM v_reembolsos_pendientes WHERE id_pedido = ped) = 100,
        'el pedido cancelado queda con reembolso pendiente por lo cobrado');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pagos SET estado = 'CONFIRMADO', metodo = 'EFECTIVO',
        fecha_validacion = now() WHERE pedido_id = %L AND tipo = 'FINAL'$q$, ped),
        'cobro en un pedido cancelado');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pagos SET fecha_reembolso = now() WHERE pedido_id = %L$q$, ped),
        'reembolso sin comprobante');
    UPDATE pagos SET fecha_reembolso = now(), comprobante_reembolso_url = 'https://x/r.pdf'
    WHERE pedido_id = ped AND estado = 'CONFIRMADO';
    PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM v_reembolsos_pendientes WHERE id_pedido = ped),
        'reembolsado ya no queda pendiente');
    PERFORM pg_temp.ok((SELECT fecha_actualizacion FROM pagos WHERE pedido_id = ped AND tipo = 'ANTICIPO') IS NOT NULL,
        'fecha_actualizacion presente');

    INSERT INTO v_pedidos (id_pedido, cliente_id, distribuidor_id, estatus, direccion_entrega)
    VALUES (gen_random_uuid(), c, d, 'PENDIENTE', 'Calle Norte 5')
    RETURNING id_pedido INTO ped;
    PERFORM pg_temp.verificar('alta por la vista');
    PERFORM pg_temp.ok((SELECT direccion FROM pedido_entrega_domicilio WHERE pedido_id = ped) = 'Calle Norte 5',
        'la vista guarda la dirección en su subtipo');
    PERFORM pg_temp.ok((SELECT cliente_id FROM pedido_cliente WHERE pedido_id = ped) = c,
        'la vista guarda al cliente en su subtipo');
    PERFORM pg_temp.ok((SELECT fecha_realizacion IS NOT NULL AND canal = 'EN_LINEA' FROM v_pedidos
        WHERE id_pedido = ped), 'la vista devuelve los valores por defecto');
    PERFORM 1 FROM v_pedidos WHERE id_pedido = ped FOR UPDATE;

    UPDATE v_pedidos SET fecha_entrega_estimada = now() + interval '1 day', estatus = 'POR_VALIDAR'
    WHERE id_pedido = ped;
    UPDATE v_pedidos SET estatus = 'EN_PROCESO' WHERE id_pedido = ped;
    PERFORM pg_temp.verificar('preparación por la vista');
    PERFORM pg_temp.ok((SELECT count(*) FROM pedido_programacion WHERE pedido_id = ped) = 1,
        'la vista guarda la fecha estimada en pedido_programacion');
    UPDATE v_pedidos SET direccion_entrega = 'Calle Sur 9' WHERE id_pedido = ped;
    PERFORM pg_temp.ok((SELECT direccion_entrega FROM v_pedidos WHERE id_pedido = ped) = 'Calle Sur 9',
        'cambio de dirección por la vista');

    PERFORM pg_temp.debe_fallar(format($q$UPDATE v_pedidos SET estatus = 'CANCELADO', cancelado_por = 'PROVEEDOR'
        WHERE id_pedido = %L$q$, ped), 'el distribuidor cancela sin motivo (vista)');
    UPDATE v_pedidos SET estatus = 'CANCELADO', cancelado_por = 'PROVEEDOR', motivo_cancelacion = 'Sin insumos',
                         fecha_cancelacion = now()
    WHERE id_pedido = ped;
    PERFORM pg_temp.verificar('cancelación por la vista');
    PERFORM pg_temp.ok((SELECT motivo FROM pedido_cancelacion WHERE pedido_id = ped) = 'Sin insumos',
        'la vista guarda la cancelación en su subtipo');

    INSERT INTO v_pedidos (id_pedido, cliente_id, distribuidor_id, estatus, direccion_entrega,
                           fecha_entrega_estimada, fecha_entrega_real)
    VALUES (gen_random_uuid(), c, d, 'ENTREGADO', 'Venta en mostrador', now(), now())
    RETURNING id_pedido INTO ped;
    PERFORM pg_temp.verificar('venta directa por la vista');
    PERFORM pg_temp.ok((SELECT canal = 'MOSTRADOR' AND tipo_entrega = 'EN_LOCAL'
                               AND direccion_entrega = 'Venta en mostrador' AND fecha_entrega_real IS NOT NULL
                        FROM v_pedidos WHERE id_pedido = ped),
        'un pedido creado ya entregado se marca como venta de mostrador');
    PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM pedido_programacion WHERE pedido_id = ped)
                       AND NOT EXISTS (SELECT 1 FROM pedido_entrega_domicilio WHERE pedido_id = ped),
        'una venta directa no guarda fecha estimada ni dirección');

    INSERT INTO v_pedidos (distribuidor_id, estatus) VALUES (d, 'ENTREGADO') RETURNING id_pedido INTO ped;
    PERFORM pg_temp.verificar('venta sin cuenta por la vista');
    PERFORM pg_temp.ok((SELECT nombre_comprador FROM v_pedidos WHERE id_pedido = ped) = 'Público general',
        'comprador sin cuenta por defecto');
    PERFORM pg_temp.debe_fallar(format($q$INSERT INTO v_pedidos (distribuidor_id, direccion_entrega)
        VALUES (%L, 'x')$q$, d), 'pedido en línea sin cliente (vista)');

    INSERT INTO v_pedidos (id_pedido, cliente_id, distribuidor_id, estatus, direccion_entrega)
    VALUES (gen_random_uuid(), c, d, 'PENDIENTE', 'Calle 4') RETURNING id_pedido INTO ped;
    INSERT INTO pagos (pedido_id, tipo, monto, referencia, estado, comprobante_url, fecha_comprobante,
                       fecha_validacion)
    VALUES (ped, 'ANTICIPO', 50, 'SFY-R1-A', 'CONFIRMADO', 'https://x/a.jpg', now(), now());
    UPDATE v_pedidos SET fecha_entrega_estimada = now() + interval '1 day', estatus = 'POR_VALIDAR'
    WHERE id_pedido = ped;
    UPDATE v_pedidos SET estatus = 'EN_PROCESO' WHERE id_pedido = ped;
    UPDATE v_pedidos SET estatus = 'CANCELADO', cancelado_por = 'CLIENTE', fecha_cancelacion = now()
    WHERE id_pedido = ped;
    PERFORM pg_temp.verificar('el cliente cancela en preparación');
    PERFORM pg_temp.ok((SELECT anticipo_retenido FROM v_pedidos WHERE id_pedido = ped),
        'si el cliente cancela en preparación el anticipo queda retenido');
    PERFORM pg_temp.ok(NOT EXISTS (SELECT 1 FROM v_reembolsos_pendientes WHERE id_pedido = ped),
        'un anticipo retenido no queda como reembolso pendiente');
    PERFORM pg_temp.debe_fallar(format($q$UPDATE pagos SET fecha_reembolso = now(),
        comprobante_reembolso_url = 'https://x/r.pdf' WHERE pedido_id = %L$q$, ped),
        'reembolsar un anticipo retenido');
    UPDATE pedido_cancelacion SET anticipo_retenido = false WHERE pedido_id = ped;
    PERFORM pg_temp.ok((SELECT anticipo_retenido FROM pedido_cancelacion WHERE pedido_id = ped),
        'la retención no se cambia a mano');

    INSERT INTO v_pedidos (id_pedido, cliente_id, distribuidor_id, estatus, direccion_entrega)
    VALUES (gen_random_uuid(), c, d, 'PENDIENTE', 'Calle 5') RETURNING id_pedido INTO ped;
    UPDATE v_pedidos SET fecha_entrega_estimada = now() + interval '1 day', estatus = 'POR_VALIDAR'
    WHERE id_pedido = ped;
    UPDATE v_pedidos SET estatus = 'CANCELADO', cancelado_por = 'CLIENTE', fecha_cancelacion = now()
    WHERE id_pedido = ped;
    PERFORM pg_temp.ok(NOT (SELECT anticipo_retenido FROM v_pedidos WHERE id_pedido = ped),
        'si el cliente cancela antes de la preparación no se retiene nada');

    INSERT INTO v_pedidos (id_pedido, cliente_id, distribuidor_id, estatus, direccion_entrega)
    VALUES (gen_random_uuid(), c, d, 'PENDIENTE', 'Calle 6') RETURNING id_pedido INTO ped;
    INSERT INTO pagos (pedido_id, tipo, monto, referencia, estado, comprobante_url, fecha_comprobante,
                       fecha_validacion)
    VALUES (ped, 'ANTICIPO', 60, 'SFY-R3-A', 'CONFIRMADO', 'https://x/a.jpg', now(), now());
    UPDATE v_pedidos SET fecha_entrega_estimada = now() + interval '1 day', estatus = 'POR_VALIDAR'
    WHERE id_pedido = ped;
    UPDATE v_pedidos SET estatus = 'EN_PROCESO' WHERE id_pedido = ped;
    UPDATE v_pedidos SET estatus = 'CANCELADO', cancelado_por = 'PROVEEDOR', motivo_cancelacion = 'Sin insumos',
                         fecha_cancelacion = now()
    WHERE id_pedido = ped;
    PERFORM pg_temp.ok(NOT (SELECT anticipo_retenido FROM v_pedidos WHERE id_pedido = ped)
                       AND (SELECT monto FROM v_reembolsos_pendientes WHERE id_pedido = ped) = 60,
        'si el distribuidor cancela en preparación debe reembolsar el anticipo');

    RAISE NOTICE 'TODAS LAS PRUEBAS PASARON';
END $$;

ROLLBACK;
