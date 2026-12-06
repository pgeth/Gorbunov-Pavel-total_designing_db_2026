BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'inspector') THEN
        CREATE ROLE inspector LOGIN PASSWORD 'NetoSQL2025';
    END IF;
END;
$$;

GRANT ALL PRIVILEGES ON SCHEMA gorbunov_food TO inspector;
GRANT USAGE ON SCHEMA information_schema, pg_catalog, exts TO inspector;
GRANT EXECUTE ON FUNCTION exts.uuid_generate_v4() TO inspector;
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON ALL TABLES IN SCHEMA gorbunov_food TO inspector;
REVOKE EXECUTE ON ALL ROUTINES IN SCHEMA gorbunov_food FROM PUBLIC;
GRANT EXECUTE ON ALL ROUTINES IN SCHEMA gorbunov_food TO inspector;

COMMIT;
