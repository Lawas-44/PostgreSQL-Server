-- Roles de grupo, uno por perfil de trabajo
CREATE ROLE rrhh_grup NOLOGIN;
CREATE ROLE analistes NOLOGIN;

-- Cuentas personales (contraseña y caducidad llegan como variables)
CREATE ROLE rrhh1 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
CREATE ROLE rrhh2 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
CREATE ROLE analista1 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
CREATE ROLE analista2 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';
CREATE ROLE analista3 LOGIN PASSWORD :'personal_password' VALID UNTIL :'caduca';

-- Pertenencia a los grupos
GRANT rrhh_grup TO rrhh1, rrhh2;
GRANT analistes TO analista1, analista2, analista3;

\c empresa

-- Personal de RRHH: gestionan los datos de los empleados, salario incluido
GRANT CONNECT ON DATABASE empresa TO rrhh_grup;
GRANT USAGE ON SCHEMA rrhh TO rrhh_grup;
GRANT SELECT, INSERT, UPDATE, DELETE ON rrhh.empleats TO rrhh_grup;
GRANT USAGE ON SEQUENCE rrhh.empleats_id_seq TO rrhh_grup;

-- Analistas: datos del ERP y de los empleados, sin el salario
GRANT CONNECT ON DATABASE empresa TO analistes;
GRANT USAGE ON SCHEMA erp, rrhh TO analistes;
GRANT SELECT ON erp.productes, erp.comandes TO analistes;
GRANT SELECT (id, nom, cognoms, departament) ON rrhh.empleats TO analistes;