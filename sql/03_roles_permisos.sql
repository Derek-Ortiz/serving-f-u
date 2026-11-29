-- =====================================================================
-- Serving for you · Base de datos definitiva
-- 03_roles_permisos.sql: usuario del backend con el mínimo de permisos.
--
-- El backend se conecta como app_backend: no es dueño de las tablas ni superusuario.
-- La contraseña NO va en el repositorio; se fija aparte, por ejemplo:
--   ALTER ROLE app_backend PASSWORD '<openssl rand -hex 24>';
-- (en el servidor lo hace deploy/init-db/99_set_backend_password.sh con APP_BACKEND_PASSWORD)
-- =====================================================================

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_backend') THEN
        CREATE ROLE app_backend LOGIN;
    END IF;
END $$;

-- Se parte de cero: quita permisos de más que pudieran venir de versiones anteriores
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC, app_backend;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC, app_backend;
GRANT USAGE ON SCHEMA public TO app_backend;

-- Usuarios: se registran y editan su perfil; nunca se borran desde la app
GRANT SELECT, INSERT, UPDATE ON distribuidores, clientes TO app_backend;

-- Catálogo y lotes: el distribuidor los administra (borrar solo lo que nunca se pidió)
GRANT SELECT, INSERT, UPDATE, DELETE ON productos, stock, productos_stock TO app_backend;

-- Pedidos y pagos: se crean y cambian de estado, pero no se borran (son el historial de ventas).
-- v_pedidos es la vista de escritura del backend; sus triggers escriben en las tablas de abajo.
GRANT SELECT, INSERT, UPDATE ON pedidos, v_pedidos, detalle_pedidos, pagos TO app_backend;
GRANT SELECT, INSERT, UPDATE ON pedido_cliente, pedido_sin_cuenta, pedido_entrega_domicilio,
                                pedido_programacion, pedido_cancelacion TO app_backend;
-- Un subtipo se quita cuando el pedido cambia de caso (por ejemplo, de domicilio a recoger)
GRANT DELETE ON pedido_cliente, pedido_sin_cuenta, pedido_entrega_domicilio,
                pedido_programacion TO app_backend;
GRANT SELECT, INSERT, UPDATE, DELETE ON detalle_pedido_lotes TO app_backend;

-- Bitácora: solo lectura (la escribe el trigger)
GRANT SELECT ON pedido_historial TO app_backend;
