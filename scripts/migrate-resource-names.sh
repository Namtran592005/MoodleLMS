#!/bin/bash
set -e

# Usage: bash scripts/migrate-resource-names.sh [--dry-run]
#
# One-time migration from the old prefixed names to the short names:
#   <project>_moodle_db_data  -> moodle_data
#   <project>_caddy_data      -> moodle_caddy_data
#   <project>_caddy_config    -> moodle_caddy_config
#   <project>_redis_data      -> moodle_redis_data
#
# The old volumes are kept afterwards for rollback. Remove them only after the
# site and its data have been checked.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_DIR"

OLD_PROJECT="${OLD_PROJECT:-moodle-server}"
DRY=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY=1 ;;
    -*) echo "Tuy chon khong hop le: $arg" >&2; exit 1 ;;
    *) echo "Tham so khong hop le: $arg" >&2; exit 1 ;;
  esac
done

PAIRS="
${OLD_PROJECT}_moodle_db_data:moodle_data
${OLD_PROJECT}_caddy_data:moodle_caddy_data
${OLD_PROJECT}_caddy_config:moodle_caddy_config
${OLD_PROJECT}_redis_data:moodle_redis_data
"

volume_has_data() {
  docker run --rm -v "$1":/v --entrypoint sh moodle-web:5.3 \
    -c 'test -n "$(ls -A /v 2>/dev/null)"' >/dev/null 2>&1
}

echo "Project cu: $OLD_PROJECT"
if [ "$DRY" -eq 1 ]; then
  echo "Dry-run: khong dung stack, khong copy volume."
fi

if [ "$DRY" -eq 0 ]; then
  echo "Dung stack de copy volume an toan"
  docker compose -p "$OLD_PROJECT" down 2>/dev/null || true
  for c in moodle_web moodle_cron moodle_caddy moodle_db moodle_redis; do
    docker rm -f "$c" >/dev/null 2>&1 || true
  done
  echo "Tao network va volume moi"
  docker compose create >/dev/null
fi

for pair in $PAIRS; do
  old="${pair%%:*}"
  new="${pair##*:}"

  if ! docker volume inspect "$old" >/dev/null 2>&1; then
    echo "Bo qua $old (khong ton tai)"
    continue
  fi

  if docker volume inspect "$new" >/dev/null 2>&1 && volume_has_data "$new"; then
    echo "Bo qua $new (da co du lieu)"
    continue
  fi

  echo "Copy $old -> $new"
  if [ "$DRY" -eq 0 ]; then
    docker run --rm \
      -v "$old":/from:ro \
      -v "$new":/to \
      --entrypoint sh moodle-web:5.3 \
      -c 'cp -a /from/. /to/'
  fi
done

if [ "$DRY" -eq 0 ]; then
  echo "Khoi dong lai voi ten moi"
  docker compose up -d
  docker compose ps
  echo
  echo "Xong. Volume cu van duoc giu de quay lui:"
  echo "  docker volume rm ${OLD_PROJECT}_moodle_db_data ${OLD_PROJECT}_caddy_data ${OLD_PROJECT}_caddy_config ${OLD_PROJECT}_redis_data"
  echo "Chi xoa sau khi da kiem tra site va du lieu."
fi
