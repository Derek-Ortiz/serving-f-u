BEGIN;

ALTER TABLE distribuidores ADD COLUMN imagen_url TEXT CHECK (TRIM(imagen_url) <> '');
ALTER TABLE clientes ADD COLUMN imagen_url TEXT CHECK (TRIM(imagen_url) <> '');

COMMIT;
