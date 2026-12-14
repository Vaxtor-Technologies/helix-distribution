-- Ejecutar una sola vez en una instalación limpia de PostgreSQL 18, como postgres.
-- Establecer después las contraseñas con \password en una sesión interactiva psql.
\set ON_ERROR_STOP on

CREATE ROLE helix_migrator LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION;
CREATE ROLE helix_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION;
CREATE ROLE helix_admin LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION;