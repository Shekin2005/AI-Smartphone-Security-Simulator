#!/bin/sh
# ==================================================
# CONTAINER ENTRYPOINT
# ==================================================
# Waits for the database, applies the schema and seeds the lab accounts,
# then hands over to the server. Set SKIP_BOOTSTRAP=1 to start the server
# without any of that (useful when the database is managed elsewhere).
# ==================================================

set -e

# --------------------------------------------------
# Guard: a loopback database URL cannot work here
# --------------------------------------------------
# Docker Compose reads a file called `.env` in the project directory for
# variable substitution, and the no-Docker setup instructions tell you to
# create exactly that file. Its DATABASE_URL points at localhost, so
# `docker compose up` without --env-file picks it up and the app then tries to
# reach PostgreSQL at 127.0.0.1 - which inside this container is the app
# itself. The symptom is a restart loop and a site that will not load.
#
# Inside this container the database is always the `db` service, so the URL is
# rebuilt from the credentials the stack was created with.

is_loopback_db() {
  case "${1:-}" in
    *@localhost:*|*@127.0.0.1:*|*@0.0.0.0:*) return 0 ;;
  esac
  return 1
}

if is_loopback_db "${DATABASE_URL:-}"; then
  echo "[entrypoint] DATABASE_URL points at loopback, which inside this container is the app itself."
  echo "[entrypoint] Using the bundled db service instead of the value from .env."
  DATABASE_URL="postgresql://${POSTGRES_USER:-smartphone}:${POSTGRES_PASSWORD:-smartphone}@db:5432/${POSTGRES_DB:-smartphone_security}"
  export DATABASE_URL
fi

if is_loopback_db "${LAB_RECOVERY_DATABASE_URL:-}"; then
  echo "[entrypoint] Ignoring LAB_RECOVERY_DATABASE_URL: it points at loopback, which cannot work here."
  unset LAB_RECOVERY_DATABASE_URL
fi

if [ "${SKIP_BOOTSTRAP:-0}" != "1" ]; then
  node /app/docker/bootstrap.mjs
else
  echo "[entrypoint] SKIP_BOOTSTRAP=1, starting without schema or seeding"
fi

exec "$@"
