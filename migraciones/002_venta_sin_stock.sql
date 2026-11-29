-- =====================================================================
-- 002 · Vender sin stock
--
-- Antes un lote no podía bajar de 0 (CHECK stock >= 0), así que la base rechazaba
-- cualquier venta mayor a lo disponible. Ahora el stock puede quedar en negativo:
-- indica unidades vendidas que quedan por surtir. Al cancelar un pedido se devuelven
-- y el lote vuelve a subir. Un lote nuevo se sigue registrando con al menos 1 unidad
-- (cantidad_inicial > 0).
-- =====================================================================
BEGIN;

ALTER TABLE stock DROP CONSTRAINT IF EXISTS stock_stock_check;

COMMENT ON COLUMN stock.stock IS 'Unidades disponibles. Puede quedar negativo: se vendió más de lo que había y queda por surtir.';

COMMIT;
