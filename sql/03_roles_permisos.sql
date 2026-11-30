DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_backend') THEN
        CREATE ROLE app_backend LOGIN;
    END IF;
END $$;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC, app_backend;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC, app_backend;
GRANT USAGE ON SCHEMA public TO app_backend;

GRANT SELECT, INSERT, UPDATE ON distribuidores, clientes TO app_backend;

GRANT SELECT, INSERT, UPDATE, DELETE ON productos, stock, productos_stock TO app_backend;

GRANT SELECT, INSERT, UPDATE ON pedidos, v_pedidos, detalle_pedidos, pagos TO app_backend;
GRANT SELECT, INSERT, UPDATE ON pedido_cliente, pedido_sin_cuenta, pedido_entrega_domicilio,
                                pedido_programacion, pedido_cancelacion TO app_backend;
GRANT DELETE ON pedido_cliente, pedido_sin_cuenta, pedido_entrega_domicilio,
                pedido_programacion TO app_backend;
GRANT SELECT, INSERT, UPDATE, DELETE ON detalle_pedido_lotes TO app_backend;

GRANT SELECT ON pedido_historial TO app_backend;

GRANT SELECT ON v_reembolsos_pendientes TO app_backend;
