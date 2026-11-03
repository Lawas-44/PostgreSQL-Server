-- Eliminar las tablas provisionales del paso 4
DROP TABLE IF EXISTS proves_erp, proves_empleats;

-- Propietarios: sin LOGIN, nadie los usa para conectarse
CREATE ROLE erp_owner NOLOGIN;
CREATE ROLE rrhh_owner NOLOGIN;

CREATE DATABASE empresa;
\c empresa

CREATE SCHEMA erp AUTHORIZATION erp_owner;
CREATE SCHEMA rrhh AUTHORIZATION rrhh_owner;

-- Datos del ERP (tablespace erp)
CREATE TABLE erp.productes (
    id    SERIAL PRIMARY KEY USING INDEX TABLESPACE erp,
    nom   VARCHAR(100),
    preu  NUMERIC(10,2),
    stock INTEGER
) TABLESPACE erp;

CREATE TABLE erp.comandes (
    id            SERIAL PRIMARY KEY USING INDEX TABLESPACE erp,
    producte_id   INTEGER,
    quantitat     INTEGER,
    data_comanda  DATE DEFAULT current_date
) TABLESPACE erp;

-- Datos de los empleados (tablespace empleats)
CREATE TABLE rrhh.empleats (
    id           SERIAL PRIMARY KEY USING INDEX TABLESPACE empleats,
    nom          VARCHAR(100),
    cognoms      VARCHAR(100),
    departament  VARCHAR(50),
    salari       NUMERIC(10,2)
) TABLESPACE empleats;

-- Transferir la propiedad a los propietarios
ALTER TABLE erp.productes OWNER TO erp_owner;
ALTER TABLE erp.comandes OWNER TO erp_owner;
ALTER TABLE rrhh.empleats OWNER TO rrhh_owner;

-- Datos de ejemplo
INSERT INTO erp.productes (nom, preu, stock) VALUES ('Monitor', 129.00, 15), ('Cadira', 89.50, 8);
INSERT INTO erp.comandes (producte_id, quantitat) VALUES (1, 2), (2, 1);
INSERT INTO rrhh.empleats (nom, cognoms, departament, salari) VALUES
    ('Héctor', 'Botet Martinez', 'Comptabilitat', 28500.00),
    ('Daniel', 'Bosca Lucena', 'Vendes', 24000.00),
    ('Ramón', 'Molina Mora', 'Logística', 22500.00);