#!/bin/sh
#
# Take a live, read-only mongodump backup of a Dokku mongo service and upload
# it to S3 in the same format as the existing Dokku backups.
#
# The dump runs in a throwaway container from a CPU-compatible mongo-tools
# image, attached to the running mongo container's network namespace. Nothing
# is stopped, restarted, or written to the mongo service. The archive is
# written to a temporary file and only kept if mongodump exits cleanly and the
# gzip stream validates.
#
# The upload uses the existing dokku/s3backup image and the service's stored
# backup credentials. It produces a tar.gz with backup/export inside, named
# mongo-<service>-<UTC timestamp>.tgz, matching the existing S3 backups.
#
# When NOTIFY_EMAIL is set and msmtp is configured, a short success email is
# sent after the S3 object has been verified. The scheduled cron entry runs as
# root so it can read the root-only /etc/msmtprc. Manual runs can be made as
# the dokku user, in which case email is skipped unless NOTIFY_EMAIL is set and
# the msmtp config is readable.
#
# Usage:
#   backup_mongo.sh              # take a backup and upload it to S3
#   backup_mongo.sh --no-upload  # take a local backup only
#   backup_mongo.sh --help       # show help
#   backup_mongo.sh --version    # print the custom mongodump version
#
# Overrides:
#   MONGO_SERVICE=mongo
#   MONGO_TOOLS_IMAGE=treestats/mongo-tools:9.0.8-100.20.1-v1
#   OUT_DIR=/var/tmp
#   S3_BUCKET=treestats-backups
#   AWS_DEFAULT_REGION=us-west-2
#   S3BACKUP_IMAGE=dokku/s3backup:0.20.0
#   BACKUP_CREDENTIALS_DIR=/var/lib/dokku/services/mongo/mongo/backup
#   KEEP_LOCAL=0
#   NOTIFY_EMAIL=
#
# If the tools image is missing, it is built from a pinned Dockerfile embedded
# below, using the running Mongo container's image as its base.
#
# Schedule (9pm Pacific / midnight Eastern, matching the existing backups):
#
#   /etc/cron.d/treestats-mongo-backup
#   NOTIFY_EMAIL=...
#   0 0 * * * root /usr/local/bin/backup_mongo.sh >> /var/log/dokku/mongo.mongo.backup.log 2>&1

set -eu
umask 077

SERVICE="${MONGO_SERVICE:-mongo}"
TOOLS_IMAGE="${MONGO_TOOLS_IMAGE:-treestats/mongo-tools:9.0.8-100.20.1-v1}"
TOOLS_VERSION=100.20.1
OUT_DIR="${OUT_DIR:-/var/tmp}"
S3_BUCKET="${S3_BUCKET:-treestats-backups}"
AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-west-2}"
S3BACKUP_IMAGE="${S3BACKUP_IMAGE:-dokku/s3backup:0.20.0}"
BACKUP_CREDENTIALS_DIR="${BACKUP_CREDENTIALS_DIR:-/var/lib/dokku/services/$SERVICE/$SERVICE/backup}"
KEEP_LOCAL="${KEEP_LOCAL:-0}"
NOTIFY_EMAIL="${NOTIFY_EMAIL:-}"
work=""
build_context=""
partial=""

# If no recipient was supplied, use the address msmtp already sends from. This
# is readable only when the script runs as root, which is how cron invokes it.
if [ -z "$NOTIFY_EMAIL" ] && [ -r /etc/msmtprc ]; then
  NOTIFY_EMAIL="$(awk '$1 == "from" { print $2; exit }' /etc/msmtprc 2>/dev/null || true)"
fi

die() {
  printf 'backup_mongo: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Take a live, read-only mongodump backup of a Dokku mongo service and upload
it to S3 in the same format as the existing Dokku backups.

The dump runs in a throwaway container from a CPU-compatible mongo-tools
image, attached to the running mongo container's network namespace. Nothing
is stopped, restarted, or written to the mongo service.

Usage:
  backup_mongo.sh
  backup_mongo.sh --no-upload
  backup_mongo.sh --help
  backup_mongo.sh --version

Overrides:
  MONGO_SERVICE=mongo
  MONGO_TOOLS_IMAGE=treestats/mongo-tools:9.0.8-100.20.1-v1
  OUT_DIR=/var/tmp
  S3_BUCKET=treestats-backups
  AWS_DEFAULT_REGION=us-west-2
  S3BACKUP_IMAGE=dokku/s3backup:0.20.0
  BACKUP_CREDENTIALS_DIR=/var/lib/dokku/services/mongo/mongo/backup
  KEEP_LOCAL=0
  NOTIFY_EMAIL=
EOF
}

read_secret() {
  if [ -r "$1" ]; then
    cat "$1"
  elif command -v sudo >/dev/null 2>&1; then
    sudo -n cat "$1"
  else
    die "cannot read $1"
  fi
}

ensure_tools_image() {
  if docker image inspect "$TOOLS_IMAGE" >/dev/null 2>&1; then
    return
  fi

  build_context="$(mktemp -d "$OUT_DIR/.mongo-tools-build.XXXXXX")"
  cat >"$build_context/Dockerfile" <<'DOCKERFILE'
ARG BASE_IMAGE=mongo:9.0.8

FROM golang:1.26.8-bookworm AS tools-build
ARG TOOLS_VERSION=100.20.1

RUN apt-get update \
  && apt-get install -y --no-install-recommends git ca-certificates \
  && rm -rf /var/lib/apt/lists/*

WORKDIR /src
RUN git clone --depth 1 --branch "$TOOLS_VERSION" \
  https://github.com/mongodb/mongo-tools.git .

RUN CGO_ENABLED=0 GOOS=linux GOARCH=amd64 GOAMD64=v1 \
  ./make build -pkgs=mongodump,mongorestore

FROM ${BASE_IMAGE}
COPY --from=tools-build /src/bin/mongodump /usr/local/bin/mongodump
COPY --from=tools-build /src/bin/mongorestore /usr/local/bin/mongorestore
DOCKERFILE

  printf 'building tools image %s from %s\n' "$TOOLS_IMAGE" "$image_ref" >&2
  docker build \
    --build-arg "BASE_IMAGE=$image_ref" \
    --build-arg "TOOLS_VERSION=$TOOLS_VERSION" \
    --file "$build_context/Dockerfile" \
    --tag "$TOOLS_IMAGE" \
    "$build_context" ||
    die "could not build tools image '$TOOLS_IMAGE'"
  docker image inspect "$TOOLS_IMAGE" >/dev/null 2>&1 ||
    die "tools image '$TOOLS_IMAGE' was not created"
  rm -rf "$build_context"
  build_context=""
}

cleanup() {
  if [ -n "$work" ]; then
    rm -rf "$work"
  fi
  if [ -n "$build_context" ]; then
    rm -rf "$build_context"
  fi
  if [ -n "$partial" ]; then
    rm -f "$partial"
  fi
}

notify_success() {
  [ -n "$NOTIFY_EMAIL" ] || return 0

  if ! command -v msmtp >/dev/null 2>&1; then
    printf 'backup_mongo: msmtp not found; skipping success email\n' >&2
    return 0
  fi

  notify_object_size="$(printf '%s\n' "$s3_info" | awk '{print $1}')"

  if {
    printf 'To: %s\n' "$NOTIFY_EMAIL"
    printf 'Subject: [treestats] Mongo backup succeeded: %s\n' "$stamp"
    printf 'Date: %s\n' "$(date '+%a, %d %b %Y %H:%M:%S %z')"
    printf '\n'
    printf 'Mongo backup completed successfully.\n\n'
    printf 'Service:       %s\n' "$SERVICE"
    printf 'S3 object:     s3://%s/%s\n' "$S3_BUCKET" "$key"
    printf 'Object size:   %s bytes\n' "$notify_object_size"
    printf 'Archive size:  %s bytes\n' "$size"
    printf 'Uploaded:      %s\n' "$s3_info"
    printf 'Source stats:  %s\n' "$stats"
    printf 'Local archive: %s\n' "$local_status"
    printf 'Log:           /var/log/dokku/mongo.mongo.backup.log\n'
  } | msmtp -a default "$NOTIFY_EMAIL"; then
    printf 'success email sent to %s\n' "$NOTIFY_EMAIL" >&2
    return 0
  fi

  printf 'backup_mongo: failed to send success email to %s\n' "$NOTIFY_EMAIL" >&2
  return 1
}

UPLOAD=1
SHOW_VERSION=0
case "${1:-}" in
  -h | --help)
    usage
    exit 0
    ;;
  --version)
    SHOW_VERSION=1
    ;;
  --no-upload)
    UPLOAD=0
    KEEP_LOCAL=1
    ;;
  "")
    ;;
  *)
    die "unknown argument: $1 (try --help)"
    ;;
esac

case "$KEEP_LOCAL" in
  0 | 1) ;;
  *) die "KEEP_LOCAL must be 0 or 1" ;;
esac

for cmd in dokku docker python3 flock gzip mktemp; do
  command -v "$cmd" >/dev/null 2>&1 || die "$cmd not found"
done

mkdir -p "$OUT_DIR"
[ -w "$OUT_DIR" ] || die "$OUT_DIR is not writable"
trap cleanup 0

status="$(dokku mongo:info "$SERVICE" --status 2>/dev/null || true)"
[ "$status" = "running" ] ||
  die "mongo service '$SERVICE' is not running (status: ${status:-unknown})"

container_id="$(dokku mongo:info "$SERVICE" --id)"
[ -n "$container_id" ] || die "no container id for mongo service '$SERVICE'"

image_ref="$(docker inspect --format '{{.Config.Image}}' "$container_id")"
[ -n "$image_ref" ] || die "could not read image of container $container_id"

ensure_tools_image

if [ "$SHOW_VERSION" = "1" ]; then
  exec docker run --rm --entrypoint /usr/local/bin/mongodump "$TOOLS_IMAGE" --version
fi

if [ "$UPLOAD" = "1" ]; then
  docker image inspect "$S3BACKUP_IMAGE" >/dev/null 2>&1 ||
    die "s3backup image '$S3BACKUP_IMAGE' not found"

  access_key_file="$BACKUP_CREDENTIALS_DIR/AWS_ACCESS_KEY_ID"
  secret_key_file="$BACKUP_CREDENTIALS_DIR/AWS_SECRET_ACCESS_KEY"
  [ -e "$access_key_file" ] || die "missing $access_key_file"
  [ -e "$secret_key_file" ] || die "missing $secret_key_file"

  AWS_ACCESS_KEY_ID="$(read_secret "$access_key_file")"
  AWS_SECRET_ACCESS_KEY="$(read_secret "$secret_key_file")"
  [ -n "$AWS_ACCESS_KEY_ID" ] || die "empty AWS access key id"
  [ -n "$AWS_SECRET_ACCESS_KEY" ] || die "empty AWS secret access key"
  export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
fi

dsn="$(dokku mongo:info "$SERVICE" --dsn)"
[ -n "$dsn" ] || die "could not read DSN for mongo service '$SERVICE'"

uri="$(python3 - "$dsn" <<'PY'
import sys, urllib.parse

u = urllib.parse.urlsplit(sys.argv[1])
if u.scheme != "mongodb":
    raise SystemExit("not a mongodb DSN")

# Keep the encoded username/password exactly as they are, but point at the
# mongo container's own localhost, which this sidecar shares.
userinfo = ""
if "@" in u.netloc:
    userinfo = u.netloc.rsplit("@", 1)[0] + "@"

port = u.port or 27017
netloc = f"{userinfo}127.0.0.1:{port}"
print(urllib.parse.urlunsplit((u.scheme, netloc, u.path, u.query, "")))
PY
)"
[ -n "$uri" ] || die "could not build a localhost URI"

stamp="$(date -u +%Y-%m-%d-%H-%M-%S)"
out="$OUT_DIR/mongo-$SERVICE-$stamp.archive.gz"
partial="$OUT_DIR/.mongo-$SERVICE-$stamp.archive.gz.partial"
[ -e "$out" ] && die "$out already exists"

# One backup at a time, including manual runs of this same script file.
if [ -f "$0" ] && [ -r "$0" ]; then
  exec 9<"$0"
else
  exec 9>"$OUT_DIR/.treestats-mongo-backup.lock"
fi
flock -n 9 || die "another mongo backup is already running"

printf 'service:     %s\ncontainer:   %s\nbase image:  %s\ntools image: %s\noutput:      %s\n\n' \
  "$SERVICE" "$container_id" "$image_ref" "$TOOLS_IMAGE" "$out" >&2

# Read-only check first: proves auth and connectivity before writing the dump.
stats="$(MONGO_URI="$uri" docker run --rm --network "container:$container_id" \
  -e MONGO_URI --entrypoint sh "$TOOLS_IMAGE" -c '
    exec mongosh --quiet "$MONGO_URI" --eval "const s = db.stats(); print(EJSON.stringify({db: db.getName(), collections: s.collections, objects: s.objects, dataSize: s.dataSize, storageSize: s.storageSize}))"
  '
)"
printf '%s\n' "$stats" >&2

# Keep the URI out of the host process list and command arguments.
MONGO_URI="$uri" python3 -c \
  'import json, os; print("uri: " + json.dumps(os.environ["MONGO_URI"]))' |
  docker run --rm -i \
    --network "container:$container_id" \
    --entrypoint /usr/local/bin/mongodump "$TOOLS_IMAGE" \
    --config /dev/stdin --gzip --archive >"$partial"

[ -s "$partial" ] || die "mongodump produced an empty file"
gzip -t "$partial" || die "mongodump output is not valid gzip"
size="$(wc -c <"$partial" | awk '{print $1}')"
[ "$size" -gt 1024 ] || die "mongodump output is suspiciously small ($size bytes)"

mv "$partial" "$out"

if [ "$UPLOAD" = "0" ]; then
  printf 'local backup ok: %s (%s bytes)\n' "$out" "$size" >&2
  exit 0
fi

key="mongo-$SERVICE-$stamp.tgz"
work="$(mktemp -d "$OUT_DIR/.mongo-upload.XXXXXX")"
mkdir -p "$work/backup"
ln "$out" "$work/backup/export" 2>/dev/null || cp -p "$out" "$work/backup/export"

printf 'uploading s3://%s/%s\n' "$S3_BUCKET" "$key" >&2

# dokku/s3backup tars /backup from / and uploads it as a .tgz. This gives the
# same backup/export layout as the backups made by the Dokku mongo plugin.
docker run --rm \
  -w / \
  -e BACKUP_SOURCE=directory \
  -e BACKUP_NAME="mongo-$SERVICE-$stamp" \
  -e BACKUP_TIMESTAMP=false \
  -e BUCKET_NAME="$S3_BUCKET" \
  -e AWS_DEFAULT_REGION="$AWS_DEFAULT_REGION" \
  -e AWS_ACCESS_KEY_ID \
  -e AWS_SECRET_ACCESS_KEY \
  -v "$work/backup:/backup:ro" \
  "$S3BACKUP_IMAGE"

s3_info="$(
  docker run --rm \
    -e AWS_DEFAULT_REGION \
    -e AWS_ACCESS_KEY_ID \
    -e AWS_SECRET_ACCESS_KEY \
    --entrypoint aws "$S3BACKUP_IMAGE" \
    s3api head-object --bucket "$S3_BUCKET" --key "$key" \
    --query '[ContentLength,LastModified]' --output text
)" || die "upload verification failed for s3://$S3_BUCKET/$key"

printf 'uploaded s3://%s/%s (%s)\n' "$S3_BUCKET" "$key" "$s3_info" >&2

rm -rf "$work"
work=""

if [ "$KEEP_LOCAL" = "1" ]; then
  local_status="kept: $out"
  printf 'kept local archive: %s\n' "$out" >&2
else
  rm -f "$out"
  local_status="removed after upload"
  printf 'removed local archive after upload: %s\n' "$out" >&2
fi

notify_success || printf 'backup_mongo: backup succeeded but notification failed\n' >&2

printf 'backup ok: s3://%s/%s\n' "$S3_BUCKET" "$key" >&2
