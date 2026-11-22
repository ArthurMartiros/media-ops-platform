#!/bin/sh
# Creates the media-api database roles and privileges.
#
# Run automatically by the official postgres image ONLY when the data
# directory is empty (first start on a fresh PVC). It is idempotent, so it can
# also be re-run by hand against an existing database:
#   kubectl exec deploy/postgres -- /docker-entrypoint-initdb.d/10-media-api-roles.sh
#
# No secrets live in this file. Passwords are read from the container
# environment (Secret "postgres-bootstrap") by psql's \getenv, so they never
# appear in process arguments, and statement/error logging is suppressed for
# this session so they never reach the server log.
set -eu

: "${POSTGRES_USER:?POSTGRES_USER must be set}"
: "${POSTGRES_DB:?POSTGRES_DB must be set}"
: "${MIGRATOR_PASSWORD:?MIGRATOR_PASSWORD must be set}"
: "${APP_PASSWORD:?APP_PASSWORD must be set}"

# Connects over the local Unix socket (the only listener during init).
psql --no-psqlrc --set=ON_ERROR_STOP=1 --quiet \
  --username="$POSTGRES_USER" --dbname="$POSTGRES_DB" <<'EOSQL'
\set ECHO none
\getenv migrator_password MIGRATOR_PASSWORD
\getenv app_password APP_PASSWORD
\getenv db_name POSTGRES_DB

-- Keep passwords out of the server log, even if a statement fails.
SET log_statement = 'none';
SET log_min_error_statement = 'panic';
SET log_min_duration_statement = -1;

BEGIN;

-- Roles (create if missing, then always (re)apply attributes and password).
SELECT 'CREATE ROLE media_api_migrator'
 WHERE NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'media_api_migrator')\gexec
SELECT 'CREATE ROLE media_api_app'
 WHERE NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = 'media_api_app')\gexec

ALTER ROLE media_api_migrator WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE
  NOREPLICATION NOBYPASSRLS PASSWORD :'migrator_password';
ALTER ROLE media_api_app WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE
  NOREPLICATION NOBYPASSRLS PASSWORD :'app_password';

-- Migrator owns the database and the application schema.
ALTER DATABASE :"db_name" OWNER TO media_api_migrator;
ALTER SCHEMA public OWNER TO media_api_migrator;

-- Only explicitly granted roles may connect or create objects.
REVOKE ALL ON DATABASE :"db_name" FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

-- Runtime role: connect, use the schema, read tables.
GRANT CONNECT ON DATABASE :"db_name" TO media_api_app;
GRANT USAGE ON SCHEMA public TO media_api_app;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO media_api_app;

-- Tables created later by migrations (owned by the migrator) are readable
-- by the runtime role automatically.
ALTER DEFAULT PRIVILEGES FOR ROLE media_api_migrator IN SCHEMA public
  GRANT SELECT ON TABLES TO media_api_app;

COMMIT;
EOSQL

echo "media-api roles and privileges configured."
