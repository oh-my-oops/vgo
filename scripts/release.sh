#!/usr/bin/env bash
# Phát hành vgo (học theo scripts/release.sh của Velox):
#   test → tăng version → commit + tag → gói nguồn + build thử gói AUR → gói .deb/.rpm
#   (build + cài thử trong container từng distro) → APK → push → GitHub Release
#   → kho chung https://pkg.ohmyoops.org (pacman + apt + dnf, Cloudflare R2) → gói AUR fcitx5-vgo.
#
#   scripts/release.sh [patch|minor|major|vX.Y.Z] [--dry-run] [--no-apk] [--no-distro] [--no-aur] [-y]
#
#   patch (mặc định) 0.1.8 → 0.1.9 · minor → 0.2.0 · major → 1.0.0 · hoặc ghi rõ vX.Y.Z
#   --dry-run  chỉ build + kiểm từ cây làm việc hiện tại; không commit, tag, push, đăng gì
#   --no-apk   không build/đính kèm APK Android
#   --no-distro  không build gói distro (Arch/.deb/.rpm), không cập nhật kho pkg.ohmyoops.org
#   --no-aur   không đẩy lên AUR
#   -y         không hỏi xác nhận
#
# Ghi chú phát hành: nếu CHANGELOG.md có mục "## vX.Y.Z" thì dùng làm nội dung release,
# không có thì GitHub tự sinh từ danh sách commit.
set -euo pipefail

REPO=oh-my-oops/vgo
PKG=fcitx5-vgo
AUR_GIT=ssh://aur@aur.archlinux.org/$PKG.git
GRADLE=android/app/build.gradle.kts
PKGBUILD_SRC=packaging/aur/PKGBUILD

RED='\033[0;31m' GREEN='\033[0;32m' YELLOW='\033[1;33m' CYAN='\033[0;36m' NC='\033[0m'
info() { echo -e "${CYAN}▸${NC} $*"; }
ok()   { echo -e "${GREEN}✓${NC} $*"; }
warn() { echo -e "${YELLOW}!${NC} $*"; }
fail() { echo -e "${RED}✗${NC} $*" >&2; exit 1; }

BUMP=patch DRY=0 NO_APK=0 NO_DISTRO=0 NO_AUR=0 YES=0
for a in "$@"; do
  case "$a" in
    patch|minor|major|v[0-9]*.[0-9]*.[0-9]*) BUMP=$a ;;
    --dry-run) DRY=1 ;;
    --no-apk)  NO_APK=1 ;;
    --no-distro) NO_DISTRO=1 ;;
    --no-aur)  NO_AUR=1 ;;
    -y)        YES=1 ;;
    *) fail "Tham số lạ: $a (xem đầu file scripts/release.sh)" ;;
  esac
done

cd "$(git rev-parse --show-toplevel)"

# ── Kiểm tra trước ───────────────────────────────────────────────────
for c in git make g++ cmake makepkg sha256sum; do
  command -v "$c" >/dev/null || fail "Thiếu lệnh: $c"
done
if (( ! NO_DISTRO )); then
  command -v podman >/dev/null || command -v docker >/dev/null ||
    fail "Cần podman hoặc docker để build gói .deb/.rpm (hoặc chạy với --no-distro)"
  gpg --list-secret-keys "$(cat packaging/repo/signing-key.fpr)" >/dev/null 2>&1 ||
    fail "Máy này không có khoá GPG ký kho (xem CAI-DAT.md mục Phát hành), hoặc chạy với --no-distro"
  command -v repo-add >/dev/null || fail "Thiếu repo-add (gói pacman) để dựng kho pacman"
  if (( ! DRY )); then
    R2_ENV=${R2_ENV_FILE:-$HOME/.config/oh-my-oops/r2.env}
    if [[ -z ${R2_ACCESS_KEY_ID:-} && -r $R2_ENV ]]; then
      set -a; . "$R2_ENV"; set +a
    fi
    [[ -n ${R2_ACCESS_KEY_ID:-} && -n ${R2_SECRET_ACCESS_KEY:-} && -n ${R2_ENDPOINT:-} ]] ||
      fail "Thiếu khoá R2: điền ~/.config/oh-my-oops/r2.env (hoặc xuất R2_ACCESS_KEY_ID / R2_SECRET_ACCESS_KEY / R2_ENDPOINT), hoặc chạy với --no-distro"
  fi
fi
if (( ! DRY )); then
  command -v gh >/dev/null || fail "Thiếu gh (GitHub CLI)"
  gh auth status >/dev/null 2>&1 || fail "gh chưa đăng nhập: gh auth login"
  [[ $(git rev-parse --abbrev-ref HEAD) == main ]] || fail "Phải đứng ở nhánh main"
  if [[ -n $(git status --porcelain --untracked-files=no) ]]; then
    git status --short --untracked-files=no
    fail "Còn thay đổi chưa commit (file ở trên). Commit hoặc stash trước."
  fi
  git fetch -q origin main
  git merge-base --is-ancestor origin/main HEAD || fail "main đang thiếu commit của origin/main: git pull trước"
  if (( ! NO_AUR )); then
    ssh -o BatchMode=yes -o ConnectTimeout=15 aur@aur.archlinux.org help >/dev/null 2>&1 ||
      fail "Chưa SSH được vào AUR (cần tài khoản AUR + SSH key, xem CAI-DAT.md mục Phát hành). Hoặc chạy với --no-aur."
  fi
fi

# ── Tính version ─────────────────────────────────────────────────────
APP_NAME=$(sed -n 's/^ *versionName = "\(.*\)"/\1/p' "$GRADLE")
APP_CODE=$(sed -n 's/^ *versionCode = \([0-9]*\)/\1/p' "$GRADLE")
[[ -n $APP_NAME && -n $APP_CODE ]] || fail "Không đọc được versionName/versionCode trong $GRADLE"
LATEST_TAG=$(git tag -l 'v*' --sort=-v:refname | head -1)
# Mốc = cái lớn hơn giữa tag mới nhất và version app Android (chưa có tag nào thì theo app).
BASE=$(printf '%s\n%s\n' "${LATEST_TAG#v}" "$APP_NAME" | grep . | sort -V | tail -1)
IFS=. read -r MA MI PA <<<"$BASE"
case "$BUMP" in
  patch) NUM="$MA.$MI.$((PA + 1))" ;;
  minor) NUM="$MA.$((MI + 1)).0" ;;
  major) NUM="$((MA + 1)).0.0" ;;
  v*)    NUM=${BUMP#v} ;;
esac
NEW=v$NUM
if (( ! DRY )); then
  git rev-parse -q --verify "refs/tags/$NEW" >/dev/null && fail "Tag $NEW đã có"
  [[ -z $(git ls-remote --tags origin "refs/tags/$NEW") ]] || fail "Tag $NEW đã có trên origin"
fi
# Bản Android: versionCode tăng 1 mỗi lần đổi versionName.
if [[ $APP_NAME == "$NUM" ]]; then NEW_CODE=$APP_CODE; else NEW_CODE=$((APP_CODE + 1)); fi

echo
echo -e "  ${CYAN}Kế hoạch phát hành${NC}$( ((DRY)) && echo ' (chạy thử, không đăng gì)')"
echo    "  ─────────────────────────────────────"
echo -e "  Version:  ${LATEST_TAG:-chưa có tag} → ${GREEN}$NEW${NC}  (Android $APP_NAME/$APP_CODE → $NUM/$NEW_CODE)"
echo    "  GitHub:   https://github.com/$REPO/releases/tag/$NEW"
echo    "  APK:      $( ((NO_APK)) && echo bỏ qua || echo "vgo-$NEW.apk")"
echo    "  Gói distro: $( ((NO_DISTRO)) && echo bỏ qua || echo "arch ubuntu24.04 ubuntu26.04 debian13 fedora45 + kho pkg.ohmyoops.org")"
echo    "  AUR:      $( ((NO_AUR || DRY)) && echo 'không đẩy' || echo "$PKG $NUM-1")"
echo    "  ─────────────────────────────────────"
if (( ! YES )); then
  read -rp "Làm tiếp? (y/N) " r
  [[ $r =~ ^[Yy]$ ]] || exit 0
fi

# ── Test ─────────────────────────────────────────────────────────────
info "Chạy make test…"
make -s test >/dev/null || fail "make test lỗi (chạy lại make test để xem chi tiết)"
ok "make test qua"

# ── Tăng version, commit, tag (huỷ lại nếu bước sau lỗi trước khi push) ──
PUSHED=0 TAGGED=0
rollback() {
  (( TAGGED && ! PUSHED )) || return 0
  warn "Có lỗi trước khi push: xoá tag $NEW và bỏ commit phát hành (thay đổi version vẫn giữ trong cây làm việc)."
  git tag -d "$NEW" >/dev/null 2>&1 || true
  git reset -q --soft HEAD~1 || true
}
trap rollback EXIT

if (( ! DRY )); then
  sed -i "s/^\( *versionName = \)\".*\"/\1\"$NUM\"/; s/^\( *versionCode = \)[0-9]*/\1$NEW_CODE/" "$GRADLE"
  sed -i "s/^pkgver=.*/pkgver=$NUM/; s/^pkgrel=.*/pkgrel=1/" "$PKGBUILD_SRC"
  git add "$GRADLE" "$PKGBUILD_SRC"
  git commit -q -m "Release $NEW"
  git tag -a "$NEW" -m "vgo $NEW"
  TAGGED=1
  ok "Commit + tag $NEW (chưa push)"
  REF=$NEW
else
  # Chạy thử: đóng gói đúng cây làm việc hiện tại, kể cả file mới chưa commit (trừ file bị ignore).
  IDX=$(mktemp)
  cp "$(git rev-parse --git-path index)" "$IDX"
  GIT_INDEX_FILE=$IDX git add -A
  REF=$(GIT_INDEX_FILE=$IDX git write-tree)
  rm -f "$IDX"
fi

# ── Gói nguồn (không kèm android/, ~18 MB) ───────────────────────────
mkdir -p dist
TAR=dist/$PKG-$NUM.tar.gz
git archive --format=tar.gz --prefix="$PKG-$NUM/" -o "$TAR" "$REF" -- . ':(exclude)android' ':(exclude).claude'
SHA=$(sha256sum "$TAR" | cut -d' ' -f1)
ok "Gói nguồn $TAR ($(du -h "$TAR" | cut -f1))"

# ── Build thử gói AUR bằng đúng PKGBUILD sẽ đăng ─────────────────────
WORK=$(mktemp -d "${TMPDIR:-/tmp}/vgo-release.XXXXXX")
sed "s/^pkgver=.*/pkgver=$NUM/; s/^pkgrel=.*/pkgrel=1/; s/^sha256sums=.*/sha256sums=('$SHA')/" \
  "$PKGBUILD_SRC" >"$WORK/PKGBUILD"
cp "$TAR" "$WORK/"
info "Build thử gói $PKG bằng makepkg (build + check + package)…"
(cd "$WORK" && makepkg -f --noconfirm >"$WORK/makepkg.log" 2>&1) ||
  fail "makepkg lỗi, xem $WORK/makepkg.log"
(cd "$WORK" && makepkg --printsrcinfo >.SRCINFO)
PKGFILE=$(cd "$WORK" && ls "$PKG-$NUM"-1-*.pkg.tar.* | head -1)
for f in usr/lib/fcitx5/libvgo.so usr/share/fcitx5/inputmethod/vgo.conf \
         usr/share/icons/hicolor/scalable/apps/org.fcitx.Fcitx5.fcitx-vgo.svg usr/share/vgo/vn-base.txt; do
  bsdtar -tf "$WORK/$PKGFILE" | grep -qx "$f" || fail "Gói thiếu file $f"
done
ok "Gói AUR build được: $WORK/$PKGFILE"

# ── Gói Arch/.deb/.rpm: build + cài thử trong container từng distro ───────
DISTRO_PKGS=()
if (( ! NO_DISTRO )); then
  info "Build gói Arch/.deb/.rpm trong container (lần đầu tải image, mất vài phút)…"
  rm -rf dist/pkgs
  packaging/build-distro.sh "$TAR" dist/pkgs >"$WORK/distro.log" 2>&1 ||
    fail "Build gói distro lỗi, xem $WORK/distro.log"
  mapfile -t DISTRO_PKGS < <(ls dist/pkgs/*/*.pkg.tar.zst dist/pkgs/*/*.deb dist/pkgs/*/*.rpm)
  ok "Gói distro: ${#DISTRO_PKGS[@]} file, đã cài thử từng cái"
  # Dựng thử kho (ký thật) vào thư mục tạm để chắc bước đăng không lỗi.
  packaging/publish-repo.sh dist/pkgs "$WORK/pages-test" >>"$WORK/distro.log" 2>&1 ||
    fail "Dựng kho lỗi, xem $WORK/distro.log"
  ok "Dựng thử kho pacman/apt/dnf được"
fi

# ── APK Android ──────────────────────────────────────────────────────
APK=
if (( ! NO_APK )); then
  info "Build APK (gradlew assembleRelease, mất vài phút)…"
  (cd android && ./gradlew -q assembleRelease) || fail "Build APK lỗi"
  META=android/app/build/outputs/apk/release/output-metadata.json
  WANT=$( ((DRY)) && echo "$APP_NAME" || echo "$NUM")
  grep -q "\"versionName\": \"$WANT\"" "$META" || fail "APK vừa build không phải bản $WANT (xem $META)"
  APK=dist/vgo-v$WANT.apk
  cp android/app/build/outputs/apk/release/app-release.apk "$APK"
  ok "APK $APK ($(du -h "$APK" | cut -f1))"
fi

if (( DRY )); then
  trap - EXIT
  echo
  ok "Chạy thử xong, không đăng gì. PKGBUILD + .SRCINFO sẽ đăng: $WORK"
  exit 0
fi

# ── Push + GitHub Release ────────────────────────────────────────────
info "Push main + tag $NEW…"
git push -q origin main
git push -q origin "$NEW"
PUSHED=1
trap - EXIT

NOTES=$WORK/notes.md
if [[ -f CHANGELOG.md ]]; then
  awk -v h="## $NEW" 'index($0, h) == 1 {on = 1; next} on && /^## v/ {exit} on' CHANGELOG.md >"$NOTES"
fi
NOTE_ARGS=(--generate-notes)
[[ -s $NOTES ]] && NOTE_ARGS=(--notes-file "$NOTES")
gh release create "$NEW" "$TAR" ${APK:+"$APK"} "${DISTRO_PKGS[@]}" --repo "$REPO" --title "vgo $NEW" "${NOTE_ARGS[@]}"
URL=https://github.com/$REPO/releases/download/$NEW/$PKG-$NUM.tar.gz
[[ $(curl -fsSL "$URL" | sha256sum | cut -d' ' -f1) == "$SHA" ]] ||
  fail "Gói nguồn tải từ GitHub không khớp sha256 — KHÔNG đẩy AUR. Kiểm $URL"
ok "GitHub Release $NEW"

# ── Kho chung oh-my-oops (pacman + apt + dnf) trên Cloudflare R2 ─────
if (( ! NO_DISTRO )); then
  MIRROR=${XDG_CACHE_HOME:-$HOME/.cache}/oh-my-oops-pkg
  packaging/sync-r2.sh pull "$MIRROR" >>"$WORK/distro.log" 2>&1 ||
    fail "Tải kho từ R2 lỗi, xem $WORK/distro.log (release GitHub đã xong)"
  packaging/publish-repo.sh dist/pkgs "$MIRROR" >>"$WORK/distro.log" 2>&1 ||
    fail "Cập nhật kho lỗi, xem $WORK/distro.log (release GitHub đã xong)"
  packaging/sync-r2.sh push "$MIRROR" >>"$WORK/distro.log" 2>&1 ||
    fail "Đẩy kho lên R2 lỗi, xem $WORK/distro.log (release GitHub đã xong)"
  got=$(curl -fsS "https://pkg.ohmyoops.org/apt/dists/noble/main/binary-amd64/Packages" | grep -c "^Version: $NUM-" || true)
  (( got > 0 )) || fail "pkg.ohmyoops.org chưa có bản $NUM sau khi đẩy — kiểm R2/tên miền"
  ok "Kho https://pkg.ohmyoops.org đã có $NUM (pacman, apt, dnf)"
fi

# ── AUR ──────────────────────────────────────────────────────────────
if (( ! NO_AUR )); then
  AUR_DIR=${XDG_CACHE_HOME:-$HOME/.cache}/vgo-aur/$PKG
  if [[ -d $AUR_DIR/.git ]]; then
    git -C "$AUR_DIR" pull -q --ff-only
  else
    git clone -q "$AUR_GIT" "$AUR_DIR"
  fi
  cp "$WORK/PKGBUILD" "$WORK/.SRCINFO" "$AUR_DIR/"
  git -C "$AUR_DIR" add PKGBUILD .SRCINFO
  git -C "$AUR_DIR" commit -q -m "Update to $NUM-1"
  git -C "$AUR_DIR" push -q origin HEAD:master
  ok "AUR: https://aur.archlinux.org/packages/$PKG ($NUM-1)"
fi

echo
echo -e "  ${GREEN}Phát hành $NEW xong${NC}"
echo    "  Cài/cập nhật trên Arch/CachyOS:  paru -S $PKG   (hoặc yay -S $PKG)"
echo    "  Kho pkg.ohmyoops.org: pacman -Syu / apt upgrade / dnf upgrade (thêm kho theo CAI-DAT.md)"
echo    "  Release:  https://github.com/$REPO/releases/tag/$NEW"
rm -rf "$WORK"
