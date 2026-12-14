-- Substitueix les contrasenyes d'exemple de 00_base.sql per les de .env.
-- Les contrasenyes arriben com a variables de psql (-v), mai escrites al fitxer.
ALTER ROLE erp_app PASSWORD :'erp_password';
ALTER ROLE laura   PASSWORD :'laura_password';
