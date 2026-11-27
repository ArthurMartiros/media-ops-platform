set -eu
# Container command of the media-api-db-init "create-roles" step (POSIX sh,
# run as `/bin/sh -c <this file>`; see ecs.tf). No secrets in this file.
#
# Environment (injected by ECS):
#   PGHOST PGPORT PGDATABASE PGSSLMODE ...  connection settings
#   PGUSER PGPASSWORD                       RDS master user (secret JSON keys)
#   MIGRATOR_PASSWORD APP_PASSWORD          role passwords (secret JSON keys)
#   CREATE_ROLES_SQL                        db-init/create-roles.sql
#
# Passwords are set with psql's \password: psql hashes them client-side into
# a SCRAM-SHA-256 verifier and sends only
#   ALTER USER <role> PASSWORD 'SCRAM-SHA-256$4096:<salt>$<stored>:<server>'
# so plaintext never reaches the server (nor its log). With no terminal,
# \password reads the new password and its confirmation from stdin, which is
# fed by the shell builtin printf: never a command-line argument or a file.
# The verifier can still be logged server-side; treat RDS logs as sensitive.

: "${PGUSER:?}" "${PGPASSWORD:?}" "${MIGRATOR_PASSWORD:?}" "${APP_PASSWORD:?}" "${CREATE_ROLES_SQL:?}"

PSQL="psql --no-psqlrc --quiet --set=ON_ERROR_STOP=1 --set=VERBOSITY=terse --set=SHOW_CONTEXT=never"

# 1. Roles, attributes, schema ownership, CONNECT. No passwords.
printf '%s\n' "$CREATE_ROLES_SQL" | $PSQL --file=-

# 2. Passwords (idempotent: rotation is a re-run with the new secrets).
#    The prompts go to stderr; nothing is echoed.
printf '%s\n%s\n' "$MIGRATOR_PASSWORD" "$MIGRATOR_PASSWORD" | $PSQL --command='\password media_api_migrator'
printf '%s\n%s\n' "$APP_PASSWORD" "$APP_PASSWORD" | $PSQL --command='\password media_api_app'

# 3. Prove both roles can log in with the injected passwords (SCRAM
#    authentication over the same connection settings). Subshells keep the
#    master credentials untouched and the passwords out of argv.
(
  PGUSER=media_api_migrator PGPASSWORD=$MIGRATOR_PASSWORD
  export PGUSER PGPASSWORD
  $PSQL --command='SELECT 1' >/dev/null
)
(
  PGUSER=media_api_app PGPASSWORD=$APP_PASSWORD
  export PGUSER PGPASSWORD
  $PSQL --command='SELECT 1' >/dev/null
)

echo "media-api role passwords set (SCRAM-SHA-256) and verified by login"
