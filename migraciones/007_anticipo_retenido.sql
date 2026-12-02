BEGIN;

ALTER TABLE pedido_cancelacion ADD COLUMN anticipo_retenido BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE pedido_cancelacion ADD CONSTRAINT pedido_cancelacion_retencion_cliente
    CHECK (NOT anticipo_retenido OR cancelado_por = 'CLIENTE');

COMMIT;
