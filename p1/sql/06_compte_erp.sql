CREATE ROLE erp_app LOGIN PASSWORD :'erp_password' CONNECTION LIMIT 45 VALID UNTIL 'infinity';

\c empresa

GRANT CONNECT ON DATABASE empresa TO erp_app;
GRANT USAGE ON SCHEMA erp TO erp_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON erp.productes, erp.comandes TO erp_app;
GRANT USAGE ON SEQUENCE erp.productes_id_seq, erp.comandes_id_seq TO erp_app;