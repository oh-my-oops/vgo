#!/usr/bin/env bash
# Thêm gói vào kho chung oh-my-oops (pacman + apt + dnf) trong thư mục <kho>, dựng lại chỉ mục
# và ký bằng khoá GPG "oh-my-oops packages". Không đẩy lên mạng — scripts/release.sh đồng bộ
# thư mục này lên Cloudflare R2 (https://pkg.ohmyoops.org).
#
#   packaging/publish-repo.sh <thư-mục-gói> <kho>
#
# <thư-mục-gói> là đầu ra của packaging/build-distro.sh: <distro>/<file>.
# Bố cục kho:
#   oh-my-oops.asc, oh-my-oops.gpg      khoá công khai (armored / binary cho apt)
#   arch/x86_64/oh-my-oops.db           kho pacman  (Server = …/arch/$arch)
#   apt/dists/<suite>/, apt/pool/       kho apt     (suite: noble resolute trixie)
#   rpm/fedora<N>/x86_64/repodata/      kho dnf     (+ rpm/oh-my-oops.repo)
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
PKGS=$(realpath "${1:?thư mục gói}")
REPO=$(realpath -m "${2:?thư mục kho}")
FPR=$(cat "$HERE/repo/signing-key.fpr")
URL=${OMO_REPO_URL:-https://pkg.ohmyoops.org}
CT=$(command -v podman || command -v docker)

gpg --list-secret-keys "$FPR" >/dev/null 2>&1 ||
  { echo "Máy này không có khoá ký $FPR (xem CAI-DAT.md mục Phát hành)" >&2; exit 1; }
sign() { gpg --batch --yes -q --local-user "$FPR" "$@"; }

suite() {
  case $1 in
    ubuntu24.04) echo noble ;;
    ubuntu26.04) echo resolute ;;
    debian13)    echo trixie ;;
    *) return 1 ;;
  esac
}

mkdir -p "$REPO/rpm"
cp "$HERE/repo/oh-my-oops.asc" "$REPO/oh-my-oops.asc"
gpg --dearmor <"$HERE/repo/oh-my-oops.asc" >"$REPO/oh-my-oops.gpg"

# ── pacman ───────────────────────────────────────────────────────────
if compgen -G "$PKGS/arch/*.pkg.tar.zst" >/dev/null; then
  A=$REPO/arch/x86_64
  mkdir -p "$A"
  new=()
  for f in "$PKGS"/arch/*.pkg.tar.zst; do
    cp "$f" "$A/"
    sign --detach-sign --no-armor -o "$A/$(basename "$f").sig" "$A/$(basename "$f")"
    new+=("$A/$(basename "$f")")
  done
  # repo-add tạo oh-my-oops.db -> .db.tar.zst dạng symlink; R2 không có symlink nên thay bằng file thật.
  for l in oh-my-oops.db oh-my-oops.db.sig oh-my-oops.files oh-my-oops.files.sig; do
    [[ -e $A/$l && ! -L $A/$l ]] && rm -f "$A/$l"
  done
  GPGKEY=$FPR repo-add -q --sign --key "$FPR" "$A/oh-my-oops.db.tar.zst" "${new[@]}"
  for l in oh-my-oops.db oh-my-oops.db.sig oh-my-oops.files oh-my-oops.files.sig; do
    [[ -L $A/$l ]] && cp --remove-destination "$(readlink -f "$A/$l")" "$A/$l"
  done
  echo "✓ pacman x86_64"
fi

# ── apt ──────────────────────────────────────────────────────────────
SUITES=()
for d in "$PKGS"/*/; do
  d=$(basename "$d")
  s=$(suite "$d") || continue
  compgen -G "$PKGS/$d/*.deb" >/dev/null || continue
  mkdir -p "$REPO/apt/pool/$s" "$REPO/apt/dists/$s/main/binary-amd64"
  cp "$PKGS/$d"/*.deb "$REPO/apt/pool/$s/"
  SUITES+=("$s")
done
if ((${#SUITES[@]})); then
  "$CT" run --rm -q -e SUITES="${SUITES[*]}" -v "$REPO/apt:/apt" docker.io/library/debian:13 bash -c '
    set -e
    apt-get update -qq && apt-get install -y -qq --no-install-recommends apt-utils >/dev/null 2>&1
    cd /apt
    for s in $SUITES; do
      apt-ftparchive packages pool/$s >dists/$s/main/binary-amd64/Packages
      gzip -9kf dists/$s/main/binary-amd64/Packages
      apt-ftparchive -o APT::FTPArchive::Release::Origin=oh-my-oops -o APT::FTPArchive::Release::Label=oh-my-oops \
        -o APT::FTPArchive::Release::Suite=$s -o APT::FTPArchive::Release::Codename=$s \
        -o APT::FTPArchive::Release::Architectures=amd64 -o APT::FTPArchive::Release::Components=main \
        release dists/$s >/tmp/Release
      mv /tmp/Release dists/$s/Release
    done'
  for s in "${SUITES[@]}"; do
    r=$REPO/apt/dists/$s
    sign --clearsign -o "$r/InRelease" "$r/Release"
    sign -abs -o "$r/Release.gpg" "$r/Release"
    echo "✓ apt $s"
  done
fi

# ── dnf ──────────────────────────────────────────────────────────────
RPMDIRS=()
for d in "$PKGS"/fedora*/; do
  [[ -d $d ]] || continue
  d=$(basename "$d")
  compgen -G "$PKGS/$d/*.rpm" >/dev/null || continue
  dst=fedora${d#fedora}/x86_64
  mkdir -p "$REPO/rpm/$dst"
  cp "$PKGS/$d"/*.rpm "$REPO/rpm/$dst/"
  RPMDIRS+=("$dst")
done
if ((${#RPMDIRS[@]})); then
  "$CT" run --rm -q -e DIRS="${RPMDIRS[*]}" -v "$REPO/rpm:/rpm" docker.io/library/fedora:45 bash -c '
    set -e
    dnf -y -q install createrepo_c >/dev/null 2>&1
    for d in $DIRS; do createrepo_c -q --update /rpm/$d; done'
  for dst in "${RPMDIRS[@]}"; do
    m=$REPO/rpm/$dst/repodata/repomd.xml
    sign -ab -o "$m.asc" "$m"
    echo "✓ dnf $dst"
  done
fi
cat >"$REPO/rpm/oh-my-oops.repo" <<EOF
[oh-my-oops]
name=oh-my-oops packages
baseurl=$URL/rpm/fedora\$releasever/\$basearch
enabled=1
gpgcheck=0
repo_gpgcheck=1
gpgkey=$URL/oh-my-oops.asc
metadata_expire=6h
EOF

# Trang landing khi mở https://pkg.ohmyoops.org (mẫu: packaging/repo/index.html, EN + VI)
FPR_SPACED=$(sed 's/.\{4\}/& /g; s/ $//' <<<"$FPR")
sed -e "s|@URL@|$URL|g" -e "s|@FPR@|$FPR|g" -e "s|@FP@|$FPR_SPACED|g" \
  "$HERE/repo/index.html" >"$REPO/index.html"
