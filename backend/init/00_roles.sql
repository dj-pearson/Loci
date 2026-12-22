-- Runs once, when the postgres volume is created, before GoTrue and storage-api start.
--
-- US-248: the postgis image is plain PostgreSQL. The roles, the auth and storage
-- schemas and their grants come with Supabase's own image, so this file supplies
-- them. GoTrue and storage-api then create the tables, and the `migrate` service
-- applies backend/migrations. Privileges on `public` belong to the migrations.
--
-- Needs psql 15 for \getenv. Running it again is safe.

\set ON_ERROR_STOP on
\getenv authenticator_password POSTGRES_PASSWORD

CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS postgis;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
        CREATE ROLE anon NOLOGIN NOINHERIT;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
        CREATE ROLE authenticated NOLOGIN NOINHERIT;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN
        CREATE ROLE service_role NOLOGIN NOINHERIT BYPASSRLS;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticator') THEN
        CREATE ROLE authenticator NOINHERIT;
    END IF;
END
$$;

-- PostgREST logs in as authenticator, which can do nothing until it switches to the
-- role named in the request's JWT.
ALTER ROLE authenticator LOGIN NOINHERIT PASSWORD :'authenticator_password';
GRANT anon, authenticated, service_role TO authenticator;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS storage;

-- auth.uid() and storage.foldername() are used in row policies, so callers need to
-- reach the schemas. The tables in auth stay closed.
GRANT USAGE ON SCHEMA auth, storage TO anon, authenticated, service_role;

-- storage-api creates its tables later, as the role running this file, and then works
-- on them as the caller. Row policies decide which objects.
ALTER DEFAULT PRIVILEGES IN SCHEMA storage GRANT ALL ON TABLES TO authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA storage GRANT ALL ON SEQUENCES TO authenticated, service_role;
