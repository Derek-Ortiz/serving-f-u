BEGIN;

DROP VIEW IF EXISTS v_pedidos;

ALTER TABLE pedidos
    ALTER COLUMN fecha_realizacion TYPE TIMESTAMPTZ USING fecha_realizacion AT TIME ZONE 'UTC',
    ALTER COLUMN fecha_realizacion SET DEFAULT now();

ALTER TABLE stock
    ALTER COLUMN caducidad TYPE TIMESTAMPTZ USING caducidad AT TIME ZONE 'UTC';

ALTER TABLE productos_stock
    ALTER COLUMN fecha_registro TYPE TIMESTAMPTZ USING fecha_registro AT TIME ZONE 'UTC',
    ALTER COLUMN fecha_registro SET DEFAULT now();

COMMENT ON COLUMN pedidos.fecha_realizacion IS 'Etapa PENDIENTE: cuándo se creó el pedido.';

COMMIT;
