-- media-api database roles on Amazon RDS for PostgreSQL (16+; dev runs 18).
--
-- Step 1 of the media-api-db-init ECS task (container "create-roles"). It runs
-- as the RDS master user BEFORE `media-api migrate up`; deployments/postgres/
-- roles.sql (step 3) grants table privileges AFTER the migrations.
--
-- Idempotent: creates the roles if missing and always (re)applies their
-- attributes. This file never handles passwords: db-init/create-roles.sh sets
-- them afterwards with psql's \password (client-side SCRAM-SHA-256 hashing),
-- so plaintext passwords never reach the server or its log. New roles have no
-- password until then and cannot log in.
--
-- RDS differences from the local initdb script
-- (infrastructure/kubernetes/overlays/local/postgres/initdb/10-media-api-roles.sh):
-- - The master user is not a superuser. It may not name SUPERUSER,
--   REPLICATION or BYPASSRLS in ALTER ROLE (not even to switch them off), so
--   those attributes are left at their CREATE ROLE defaults (off) and are
--   asserted at the end instead.
-- - It needs membership in media_api_migrator (SET, to hand over schema
--   ownership; INHERIT, so roles.sql can grant on the migrator's tables).
-- - The database stays owned by the master user. The migrator gets CREATE on
--   the database only for the moment of taking over the public schema
--   (ALTER SCHEMA ... OWNER requires it), then loses it again.

\set ON_ERROR_STOP on
\set ECHO none
\set VERBOSITY terse
\set SHOW_CONTEXT never

\getenv db_name PGDATABASE

-- \password (next step) hashes with the server's password_encryption; refuse
-- anything weaker than SCRAM before any role is touched.
DO $$
BEGIN
  IF current_setting('password_encryption') <> 'scram-sha-256' THEN
    RAISE EXCEPTION 'password_encryption must be scram-sha-256 (is %)', current_setting('password_encryption');
  END IF;
END
$$;

BEGIN;

-- Roles: create if missing, then always (re)apply attributes.
SELECT 'CREATE ROLE media_api_migrator'
 WHERE NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'media_api_migrator')\gexec
SELECT 'CREATE ROLE media_api_app'
 WHERE NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'media_api_app')\gexec

ALTER ROLE media_api_migrator WITH LOGIN NOCREATEDB NOCREATEROLE;
ALTER ROLE media_api_app WITH LOGIN NOCREATEDB NOCREATEROLE;

-- Master user: act as the migrator (schema ownership hand-over here, table
-- grants in roles.sql). Not granted the runtime role.
GRANT media_api_migrator TO CURRENT_USER WITH INHERIT TRUE, SET TRUE;

-- The migrator owns the application schema. ALTER SCHEMA ... OWNER requires
-- the new owner to hold CREATE on the database, so grant it just for this
-- statement. (Owner unchanged on re-runs: no check, no effect.)
GRANT CREATE ON DATABASE :"db_name" TO media_api_migrator;
ALTER SCHEMA public OWNER TO media_api_migrator;
REVOKE CREATE ON DATABASE :"db_name" FROM media_api_migrator;

-- Only the two application roles (and the master user, as database owner)
-- may connect. roles.sql repeats the CONNECT grants and TEMPORARY revoke.
REVOKE CONNECT, TEMPORARY ON DATABASE :"db_name" FROM PUBLIC;
GRANT CONNECT ON DATABASE :"db_name" TO media_api_migrator, media_api_app;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

COMMIT;

-- Fail the task unless the roles are exactly as intended.
DO $$
DECLARE
  bad text;
BEGIN
  SELECT string_agg(rolname, ', ') INTO bad
    FROM pg_catalog.pg_roles
   WHERE rolname IN ('media_api_migrator', 'media_api_app')
     AND (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls OR NOT rolcanlogin);
  IF bad IS NOT NULL THEN
    RAISE EXCEPTION 'unexpected role attributes: %', bad;
  END IF;

  IF (SELECT count(*) FROM pg_catalog.pg_roles
       WHERE rolname IN ('media_api_migrator', 'media_api_app')) <> 2 THEN
    RAISE EXCEPTION 'media-api roles missing';
  END IF;

  IF (SELECT nspowner::regrole::text FROM pg_catalog.pg_namespace WHERE nspname = 'public')
     <> 'media_api_migrator' THEN
    RAISE EXCEPTION 'schema public is not owned by media_api_migrator';
  END IF;

  IF has_database_privilege('media_api_migrator', current_database(), 'CREATE') THEN
    RAISE EXCEPTION 'media_api_migrator must not keep CREATE on the database';
  END IF;
END
$$;

\echo media-api roles configured (media_api_migrator, media_api_app); setting passwords
