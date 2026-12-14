-- Ejemplo de ampliación: ejecutar una sola vez como postgres, tras create-roles.sql.
-- Reutiliza los roles compartidos de Helix y sus contraseñas existentes.
\set ON_ERROR_STOP on

CREATE DATABASE identity OWNER helix_migrator;

REVOKE ALL ON DATABASE identity FROM PUBLIC;
GRANT CONNECT ON DATABASE identity TO helix_app, helix_admin;
-- Administración de identity por herencia del propietario, sin superusuario del servidor.
GRANT helix_migrator TO helix_admin;

\connect identity
ALTER SCHEMA public OWNER TO helix_migrator;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO helix_app;

GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO helix_app;
GRANT USAGE, SELECT, UPDATE ON ALL SEQUENCES IN SCHEMA public TO helix_app;

-- El seeder crea los objetos como helix_migrator. Estas reglas también
-- conceden los permisos necesarios a API/worker en las futuras migraciones.
ALTER DEFAULT PRIVILEGES FOR ROLE helix_migrator IN SCHEMA public
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO helix_app;
ALTER DEFAULT PRIVILEGES FOR ROLE helix_migrator IN SCHEMA public
    GRANT USAGE, SELECT, UPDATE ON SEQUENCES TO helix_app;
