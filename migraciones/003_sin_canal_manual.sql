BEGIN;

UPDATE pedidos SET canal = 'EN_LINEA' WHERE canal = 'MANUAL';

ALTER TABLE pedidos DROP CONSTRAINT IF EXISTS pedidos_canal_check;
ALTER TABLE pedidos ADD CONSTRAINT pedidos_canal_check CHECK (canal IN ('EN_LINEA', 'MOSTRADOR'));

COMMENT ON COLUMN pedidos.canal IS 'EN_LINEA (app) o MOSTRADOR (venta directa, un solo pago).';

COMMIT;
