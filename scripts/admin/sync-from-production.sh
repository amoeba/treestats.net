#!/bin/sh
#
# Replace the local treestats-dev database with a copy of production.
#
# The dump is made by /usr/local/bin/backup_mongo.sh on the server (installed by
# runbooks/treestats-server-setup.atrb) rather than `dokku mongo:export`, because
# the mongodump in the stock mongo image doesn't run on the server's CPU.

set -eu

REMOTE_DB="mongo"
LOCAL_DB="treestats-dev"
EXPORT_FILE="mongo-export"
PARTIAL_FILE="$EXPORT_FILE.partial"

die() {
  echo "$*" >&2
  exit 1
}

if [ $# -ne 1 ] || [ -z "$1" ]; then
  cat >&2 <<'USAGE'
Usage: scripts/admin/sync-from-production.sh HOST

HOST is an SSH destination whose user is in the docker group.
Set MONGO_CONTAINER to restore into a container other than the Compose service.
USAGE
  exit 1
fi

HOST=$1

cd "$(dirname "$0")/../.."

# Check the local side first so we don't dump production for nothing.
CONTAINER_ID="${MONGO_CONTAINER:-$(docker compose ps -q mongo)}"
[ -n "$CONTAINER_ID" ] ||
  die "MongoDB isn't running. Start it with: docker compose up -d mongo"
docker exec "$CONTAINER_ID" mongosh --quiet --eval "db.runCommand({ping: 1}).ok" >/dev/null ||
  die "Can't connect to MongoDB in container $CONTAINER_ID."

trap 'rm -f "$PARTIAL_FILE"' EXIT
trap 'exit 1' HUP INT TERM

echo "Dumping production database on $HOST..."
ssh "$HOST" sh -s >"$PARTIAL_FILE" <<'REMOTE' || die "Production dump failed."
set -eu
dir="$(mktemp -d /var/tmp/treestats-sync.XXXXXX)"
trap 'rm -rf "$dir"' EXIT
trap 'exit 1' HUP INT TERM
OUT_DIR="$dir" /usr/local/bin/backup_mongo.sh --no-upload </dev/null >&2
cat "$dir"/mongo-*.archive.gz
REMOTE

[ -s "$PARTIAL_FILE" ] || die "Production dump is empty."
gzip -t <"$PARTIAL_FILE" || die "Production dump is not valid gzip."
mv "$PARTIAL_FILE" "$EXPORT_FILE"

echo "Replacing $LOCAL_DB in container $CONTAINER_ID..."
docker exec "$CONTAINER_ID" mongosh --quiet "$LOCAL_DB" --eval "db.dropDatabase()"
docker exec -i "$CONTAINER_ID" mongorestore --gzip --archive \
  --nsInclude "$REMOTE_DB.*" \
  --nsFrom "$REMOTE_DB.*" --nsTo "$LOCAL_DB.*" <"$EXPORT_FILE"

echo "Done."
