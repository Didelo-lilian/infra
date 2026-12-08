#!/bin/sh
# Rehearses an update on a copy of the live data: restores the newest backup into a scratch database with the image that
# runs now, migrates the copy with the image given as the argument and checks the schema. The live database is never
# touched. Run on the server from /srv/stacks/athlete-panel (docs/runbooks/athlete-panel.md):
#   sudo sh bin/rehearse-upgrade.sh ghcr.io/bidulelabs/athlete-panel:vX.Y.Z@sha256:...
# shellcheck disable=SC2016 # the quoted scripts expand in the container, not here
set -eu
new_image=$1
override=$(mktemp)
printf 'services:\n  migrate:\n    image: %s\n' "$new_image" > "$override"

in_service() {
  docker compose -f compose.yaml -f "$override" --profile tools run -T --rm --no-deps "$1" sh /opt/athlete/env.sh admin sh -c "$2" </dev/null
}
cleanup() {
  in_service restore-test 'psql --no-psqlrc -q "$DATABASE_URL" -c "DROP DATABASE IF EXISTS rehearsal"'
  rm -f "$override"
}
trap cleanup EXIT

docker pull -q "$new_image" >/dev/null
in_service restore-test '
  set -eu
  archive=$(ls -1t /backups/*.fgr | head -n 1)
  echo "archive: $(basename "$archive")"
  scratch=${DATABASE_URL%/*}/rehearsal
  psql --no-psqlrc -q "$DATABASE_URL" -c "DROP DATABASE IF EXISTS rehearsal" -c "CREATE DATABASE rehearsal"
  ADMIN_DATABASE_URL=$scratch pnpm exec tsx scripts/restore.ts "$archive" --confirm-replace --source-dir /tmp/restored >/dev/null
  echo "restored with the running image: $(psql --no-psqlrc -At "$scratch" -c "select count(*) from host.migrations") migrations"'
in_service migrate '
  scratch=${DATABASE_URL%/*}/rehearsal
  export DATABASE_URL=$scratch ADMIN_DATABASE_URL=$scratch
  pnpm db:migrate
  echo "migrated with the new image: $(psql --no-psqlrc -At "$scratch" -c "select count(*) from host.migrations") migrations"
  DATABASE_URL=postgresql://athlete_panel_app:$(cat /run/secrets/app_db_password)@db:5432/rehearsal ADMIN_DATABASE_URL= pnpm ops verify-schema'
echo "upgrade rehearsal passed"
