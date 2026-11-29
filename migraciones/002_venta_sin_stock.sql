BEGIN;

ALTER TABLE stock DROP CONSTRAINT IF EXISTS stock_stock_check;

COMMENT ON COLUMN stock.stock IS 'Unidades disponibles. Puede quedar negativo: se vendió más de lo que había y queda por surtir.';

COMMIT;
