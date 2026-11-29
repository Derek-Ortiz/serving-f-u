-- =====================================================================
-- 003 · Sin canal MANUAL
--
-- La aplicación no contempla pedidos capturados a mano por el distribuidor, así que
-- pedidos.canal queda en EN_LINEA o MOSTRADOR. Un pedido MANUAL (si hubiera) seguía el
-- mismo flujo que EN_LINEA (anticipo + saldo), por eso pasa a EN_LINEA.
-- =====================================================================
BEGIN;

UPDATE pedidos SET canal = 'EN_LINEA' WHERE canal = 'MANUAL';

ALTER TABLE pedidos DROP CONSTRAINT IF EXISTS pedidos_canal_check;
ALTER TABLE pedidos ADD CONSTRAINT pedidos_canal_check CHECK (canal IN ('EN_LINEA', 'MOSTRADOR'));

COMMENT ON COLUMN pedidos.canal IS 'EN_LINEA (app) o MOSTRADOR (venta directa, un solo pago).';

COMMIT;
