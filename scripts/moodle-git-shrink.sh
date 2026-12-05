#!/bin/bash
# Thay .git cua Moodle bang ban clone depth 1 cua dung commit dang chay.
# Muc tieu: giam dung luong lich su ma khong dung ma nguon, plugin hay config.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_DIR" || exit 1

MOODLE_DIR="moodle"
GIT_DIR="$MOODLE_DIR/.git"
TMP_DIR=""
SWAPPED=0
OLD_HEAD=""
NEW_HEAD=""
BEFORE_CONFIG=""

DRY=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY=1 ;;
    -*) echo "Tuy chon khong hop le: $arg" >&2; exit 1 ;;
    *) echo "Tham so khong hop le: $arg" >&2; exit 1 ;;
  esac
done

cleanup() {
  if [ "$SWAPPED" -eq 0 ] && [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

fail() {
  echo "LOI: $*" >&2
  if [ "$SWAPPED" -eq 1 ]; then
    echo "Dang khoi phuc .git cu..." >&2
    rm -rf "$GIT_DIR"
    mv "$TMP_DIR/old.git" "$GIT_DIR" 2>/dev/null || true
    git -C "$MOODLE_DIR" reset --mixed HEAD >/dev/null 2>&1 || true
    SWAPPED=0
  fi
  exit 1
}

[ -d "$GIT_DIR" ] || { echo "Khong co $GIT_DIR; bo qua."; exit 0; }
command -v git >/dev/null 2>&1 || { echo "Khong co git tren host." >&2; exit 1; }

git -C "$MOODLE_DIR" rev-parse --git-dir >/dev/null 2>&1 || fail "$MOODLE_DIR khong phai git repo"

BRANCH="$(git -C "$MOODLE_DIR" symbolic-ref --short HEAD 2>/dev/null || true)"
[ -n "$BRANCH" ] || fail "Moodle dang detached HEAD; chuyen ve nhanh truoc khi chay."
REMOTE="$(git -C "$MOODLE_DIR" remote get-url origin 2>/dev/null || true)"
[ -n "$REMOTE" ] || fail "Khong tim thay remote origin trong $GIT_DIR."

OLD_HEAD="$(git -C "$MOODLE_DIR" rev-parse HEAD)" || fail "Khong doc duoc HEAD."
BEFORE_STATUS="$(git -C "$MOODLE_DIR" status --porcelain | sort)"
BEFORE_TRACKED="$(git -C "$MOODLE_DIR" status --porcelain --untracked-files=no)"
if [ -n "$BEFORE_TRACKED" ]; then
  echo "Co thay doi chua commit trong $MOODLE_DIR:" >&2
  printf '%s\n' "$BEFORE_TRACKED" >&2
  fail "Commit hoac stash thay doi truoc khi thu gon."
fi
if [ -f "$MOODLE_DIR/config.php" ]; then
  BEFORE_CONFIG="$(sha256sum "$MOODLE_DIR/config.php" | cut -d' ' -f1)"
fi

COUNT="$(git -C "$MOODLE_DIR" rev-list --count HEAD 2>/dev/null || echo 0)"
SHALLOW="$(git -C "$MOODLE_DIR" rev-parse --is-shallow-repository 2>/dev/null || echo false)"
OLD_SIZE_KB="$(du -sk "$GIT_DIR" 2>/dev/null | cut -f1)"
OLD_SIZE_H="$(du -sh "$GIT_DIR" 2>/dev/null | cut -f1)"

echo "Repo:       $MOODLE_DIR/"
echo "Nhanh:      $BRANCH"
echo "Commit:     $OLD_HEAD"
echo "Lich su:    $COUNT commit (shallow=$SHALLOW), .git = $OLD_SIZE_H"

if [ "$COUNT" = "1" ] && [ "$SHALLOW" = "true" ]; then
  echo "Lich su da toi thieu (1 commit, shallow). Khong can lam gi."
  exit 0
fi

echo "Kiem tra origin..."
REMOTE_HEADS="$(git -C "$MOODLE_DIR" ls-remote --heads origin 2>/dev/null || true)"
if [ -z "$REMOTE_HEADS" ]; then
  fail "Khong doc duoc danh sach nhanh tren origin (kiem tra mang/quyen)."
fi

# Uu tien nhanh upstream; neu khong co thi tim nhanh remote tro dung commit.
REMOTE_BRANCH=""
UPSTREAM="$(git -C "$MOODLE_DIR" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || true)"
case "$UPSTREAM" in
  origin/*) REMOTE_BRANCH="${UPSTREAM#origin/}" ;;
esac
if [ -z "$REMOTE_BRANCH" ]; then
  MATCHES="$(printf '%s\n' "$REMOTE_HEADS" | awk -v h="$OLD_HEAD" '$1 == h { sub("refs/heads/", "", $2); print $2 }')"
  MATCH_COUNT="$(printf '%s\n' "$MATCHES" | grep -c . || true)"
  [ "$MATCH_COUNT" = "1" ] || fail "Khong xac dinh duoc nhanh remote cho commit $OLD_HEAD."
  REMOTE_BRANCH="$MATCHES"
fi

REMOTE_HEAD="$(printf '%s\n' "$REMOTE_HEADS" | awk -v r="refs/heads/$REMOTE_BRANCH" '$2 == r { print $1 }' | head -n1)"
if [ -z "$REMOTE_HEAD" ]; then
  fail "Khong doc duoc $REMOTE_BRANCH tren origin."
fi
if [ "$REMOTE_HEAD" != "$OLD_HEAD" ]; then
  echo "origin/$REMOTE_BRANCH = $REMOTE_HEAD" >&2
  echo "HEAD dang chay         = $OLD_HEAD" >&2
  fail "Ban dang chay khac origin; cap nhat code truoc roi thu lai."
fi

TMP_DIR="$(mktemp -d "$PROJECT_DIR/.git-shrink.XXXXXX")" || fail "Khong tao duoc thu muc tam."
echo "Dang tai ban clone depth 1 cua $REMOTE_BRANCH..."
if ! git clone --depth 1 --no-checkout --branch "$REMOTE_BRANCH" "$REMOTE" "$TMP_DIR/repo"; then
  fail "git clone that bai."
fi
if [ "$BRANCH" != "$REMOTE_BRANCH" ]; then
  git -C "$TMP_DIR/repo" branch -m "$BRANCH" || fail "Khong doi duoc ten nhanh clone."
fi

NEW_HEAD="$(git -C "$TMP_DIR/repo" rev-parse HEAD 2>/dev/null || true)"
[ "$NEW_HEAD" = "$OLD_HEAD" ] || fail "Commit cua ban clone khong khop HEAD ($NEW_HEAD)."

NEW_SIZE_KB="$(du -sk "$TMP_DIR/repo/.git" 2>/dev/null | cut -f1)"
NEW_SIZE_H="$(du -sh "$TMP_DIR/repo/.git" 2>/dev/null | cut -f1)"
echo "Ban clone moi: $NEW_SIZE_H"

if [ -z "$OLD_SIZE_KB" ] || [ -z "$NEW_SIZE_KB" ]; then
  fail "Khong doc duoc dung luong .git."
fi
if [ "$NEW_SIZE_KB" -ge "$OLD_SIZE_KB" ]; then
  echo "Ban moi khong nho hon ($NEW_SIZE_H >= $OLD_SIZE_H); giu nguyen .git cu."
  exit 0
fi

echo
echo "Ke hoach: thay $GIT_DIR ($OLD_SIZE_H) bang ban clone depth 1 ($NEW_SIZE_H)."
echo "Ma nguon, plugin/theme untracked va config.php duoc giu nguyen."
echo "Container khong can dung; website tiep tuc chay."
echo

if [ "$DRY" -eq 1 ]; then
  echo "Dry-run: khong thay doi gi."
  exit 0
fi

read -p "Go 'XOA' de xac nhan: " ANSWER
[ "$ANSWER" = "XOA" ] || { echo "Da huy."; exit 0; }

mv "$GIT_DIR" "$TMP_DIR/old.git" || fail "Khong di chuyen duoc .git cu."
SWAPPED=1
mv "$TMP_DIR/repo/.git" "$GIT_DIR" || fail "Khong di chuyen duoc .git moi."

git -C "$MOODLE_DIR" reset --mixed HEAD >/dev/null 2>&1 || fail "git reset --mixed that bai."

AFTER_HEAD="$(git -C "$MOODLE_DIR" rev-parse HEAD 2>/dev/null || true)"
[ "$AFTER_HEAD" = "$OLD_HEAD" ] || fail "HEAD sau khi thay doi ($AFTER_HEAD)."
AFTER_COUNT="$(git -C "$MOODLE_DIR" rev-list --count HEAD 2>/dev/null || echo 0)"
AFTER_SHALLOW="$(git -C "$MOODLE_DIR" rev-parse --is-shallow-repository 2>/dev/null || echo false)"
AFTER_STATUS="$(git -C "$MOODLE_DIR" status --porcelain | sort)"
if [ "$BEFORE_STATUS" != "$AFTER_STATUS" ]; then
  echo "Truoc:" >&2
  printf '%s\n' "$BEFORE_STATUS" >&2
  echo "Sau:" >&2
  printf '%s\n' "$AFTER_STATUS" >&2
  fail "Trang thai working tree thay doi."
fi
if [ -n "$BEFORE_CONFIG" ]; then
  AFTER_CONFIG="$(sha256sum "$MOODLE_DIR/config.php" | cut -d' ' -f1)"
  [ "$BEFORE_CONFIG" = "$AFTER_CONFIG" ] || fail "config.php da thay doi."
fi
if [ "$AFTER_COUNT" != "1" ] || [ "$AFTER_SHALLOW" != "true" ]; then
  fail "Kiem tra lich su sau khi thay doi that bai (count=$AFTER_COUNT shallow=$AFTER_SHALLOW)."
fi

rm -rf "$TMP_DIR/old.git"
SWAPPED=0
rm -rf "$TMP_DIR"
TMP_DIR=""

FINAL_SIZE_H="$(du -sh "$GIT_DIR" 2>/dev/null | cut -f1)"
echo
echo "Xong. .git: $OLD_SIZE_H -> $FINAL_SIZE_H"
echo "HEAD: $AFTER_HEAD ($AFTER_COUNT commit, shallow=$AFTER_SHALLOW)"
echo "Kiem tra:"
echo "  git -C $MOODLE_DIR status --short"
echo "  docker compose ps"
