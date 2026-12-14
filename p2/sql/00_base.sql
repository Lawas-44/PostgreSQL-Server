-- Script de dades inicials proporcionat per l'enunciat (sense modificar)
-- S'executa sobre la base de dades "empresa"

-- Propietaris de les dades: no es poden connectar
CREATE ROLE erp NOLOGIN;
CREATE ROLE rrhh NOLOGIN;
CREATE SCHEMA erp AUTHORIZATION erp;
CREATE SCHEMA rrhh AUTHORIZATION rrhh;

SET ROLE erp;
CREATE TABLE erp.productes (
    id    INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nom   TEXT NOT NULL,
    preu  NUMERIC(10,2) NOT NULL,
    estoc INTEGER NOT NULL CHECK (estoc >= 0)
);
CREATE TABLE erp.comandes (
    id          INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    producte_id INTEGER NOT NULL REFERENCES erp.productes (id),
    quantitat   INTEGER NOT NULL CHECK (quantitat > 0),
    estat       TEXT NOT NULL DEFAULT 'pendent'
                CHECK (estat IN ('pendent', 'enviada', 'anul·lada')),
    creada      TIMESTAMPTZ NOT NULL DEFAULT now()
);
INSERT INTO erp.productes (nom, preu, estoc)
VALUES ('Teclat', 25, 100), ('Monitor', 180, 10);
RESET ROLE;

SET ROLE rrhh;
CREATE TABLE rrhh.empleats (
    id     INTEGER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    nom    TEXT NOT NULL,
    salari NUMERIC(10,2) NOT NULL CHECK (salari > 0)
);
INSERT INTO rrhh.empleats (nom, salari)
VALUES ('Empleat 1', 24000), ('Empleat 2', 31000);
RESET ROLE;

-- Comptes de connexió (contrasenyes d'exemple)
CREATE ROLE erp_app LOGIN PASSWORD 'exemple';
GRANT USAGE ON SCHEMA erp TO erp_app;
GRANT SELECT ON erp.productes TO erp_app;
GRANT SELECT, INSERT, UPDATE ON erp.comandes TO erp_app;

CREATE ROLE g_rrhh NOLOGIN;
GRANT USAGE ON SCHEMA rrhh TO g_rrhh;
GRANT SELECT, INSERT, UPDATE, DELETE ON rrhh.empleats TO g_rrhh;
CREATE ROLE laura LOGIN PASSWORD 'exemple' IN ROLE g_rrhh;
