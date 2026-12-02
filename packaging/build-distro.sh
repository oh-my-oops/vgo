#!/usr/bin/env bash
# Build gói .pkg.tar.zst/.deb/.rpm của vgo cho từng distro, trong container (podman hoặc docker),
# rồi cài thử gói vừa build trong container sạch và kiểm libvgo.so khớp bản fcitx5 của distro đó.
#
#   packaging/build-distro.sh <gói-nguồn.tar.gz> <thư-mục-ra> [distro...]
#
# distro: arch ubuntu24.04 ubuntu26.04 debian13 fedora45 (bỏ trống = tất cả)
# Mỗi distro phải có gói riêng: libvgo.so build theo đúng header fcitx5 của distro.
set -euo pipefail

ALL="arch ubuntu24.04 ubuntu26.04 debian13 fedora45"
TAR=$(realpath "${1:?gói nguồn .tar.gz}")
OUT=$(realpath -m "${2:?thư mục ra}")
shift 2
TARGETS=${*:-$ALL}

CT=$(command -v podman || command -v docker || true)
[[ -n $CT ]] || { echo "Cần podman hoặc docker" >&2; exit 1; }

# distro -> image, kiểu gói, hậu tố release (version gói = X.Y.Z-<release>)
image() {
  case $1 in
    arch)        echo docker.io/library/archlinux:base-devel ;;
    ubuntu24.04) echo docker.io/library/ubuntu:24.04 ;;
    ubuntu26.04) echo docker.io/library/ubuntu:26.04 ;;
    debian13)    echo docker.io/library/debian:13 ;;
    fedora45)    echo docker.io/library/fedora:45 ;;
    *) echo "distro lạ: $1" >&2; return 1 ;;
  esac
}
release() {
  case $1 in
    ubuntu*|debian*) echo "1~$1" ;;
    fedora*)         echo "1.fc${1#fedora}" ;;
    arch)            echo 1 ;;
  esac
}

# Chạy trong container: cài công cụ build, build, chạy test, đóng gói.
BUILD_DEB='set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends cmake g++ make extra-cmake-modules pkg-config \
  libfcitx5core-dev libfcitx5config-dev libfcitx5utils-dev fcitx5-modules-dev dpkg-dev file >/dev/null
mkdir -p /b && tar -xzf /src.tar.gz -C /b --strip-components=1 && cd /b
make -s test >/dev/null
cmake -B build -S . -DCMAKE_BUILD_TYPE=Release -DVGO_VERSION="$VER" -DVGO_PKG_RELEASE="$REL" -Wno-dev >/dev/null
cmake --build build -j4 >/dev/null
cd build && cpack -G DEB >/dev/null && cp ./*.deb /out/'

BUILD_RPM='set -e
dnf -y -q install cmake gcc-c++ make extra-cmake-modules fcitx5-devel rpm-build file >/dev/null
mkdir -p /b && tar -xzf /src.tar.gz -C /b --strip-components=1 && cd /b
make -s test >/dev/null
cmake -B build -S . -DCMAKE_BUILD_TYPE=Release -DVGO_VERSION="$VER" -DVGO_PKG_RELEASE="$REL" -Wno-dev >/dev/null
cmake --build build -j4 >/dev/null
cd build && cpack -G RPM >/dev/null && cp ./*.rpm /out/'

# Arch: dùng đúng packaging/aur/PKGBUILD trong gói nguồn, build bằng makepkg với cờ biên dịch
# mặc định của Arch (chạy mọi CPU x86-64; không build trên CachyOS vì CachyOS có -march=native).
BUILD_ARCH='set -e
pacman -Syu --noconfirm --needed cmake extra-cmake-modules fcitx5 >/dev/null 2>&1
useradd -m b && mkdir /w && cd /w
cp /src.tar.gz fcitx5-vgo-$VER.tar.gz
tar -xzf /src.tar.gz --strip-components=3 fcitx5-vgo-$VER/packaging/aur/PKGBUILD
sha=$(sha256sum fcitx5-vgo-$VER.tar.gz | cut -d" " -f1)
sed -i "s/^pkgver=.*/pkgver=$VER/; s/^pkgrel=.*/pkgrel=1/; s/^sha256sums=.*/sha256sums=($sha)/" PKGBUILD
chown -R b /w
if ! runuser -u b -- makepkg --noconfirm >/w/log 2>&1; then tail -20 /w/log; exit 1; fi
cp fcitx5-vgo-$VER-1-*.pkg.tar.zst /out/'

# Cài thử trong container SẠCH (chỉ có fcitx5 của distro): mọi symbol của libvgo.so phải
# tìm thấy (ldd -r), file cấu hình + icon + từ điển phải có.
CHECK='set -e
so=$(ls /usr/lib/*/fcitx5/libvgo.so /usr/lib64/fcitx5/libvgo.so /usr/lib/fcitx5/libvgo.so 2>/dev/null | head -1)
test -n "$so" || { echo "không thấy libvgo.so"; exit 1; }
if ldd -r "$so" 2>&1 | grep -E "not found|undefined symbol"; then echo "libvgo.so không khớp fcitx5 của distro"; exit 1; fi
for f in /usr/share/fcitx5/addon/vgo.conf /usr/share/fcitx5/inputmethod/vgo.conf \
         /usr/share/icons/hicolor/scalable/apps/org.fcitx.Fcitx5.fcitx-vgo.svg /usr/share/vgo/vn-base.txt; do
  test -f "$f" || { echo "thiếu $f"; exit 1; }
done
echo "OK $so"'

VER=$(basename "$TAR" .tar.gz); VER=${VER##*-}
mkdir -p "$OUT"
for d in $TARGETS; do
  img=$(image "$d"); rel=$(release "$d"); img_check=$img
  tmp=$(mktemp -d); chmod 777 "$tmp"
  echo "▸ $d: build $VER-$rel"
  case $d in
    arch)    build=$BUILD_ARCH; ext=pkg.tar.zst
             img_check=docker.io/library/archlinux:latest
             install="pacman -Syu --noconfirm >/dev/null 2>&1 && pacman -U --noconfirm /out/*.pkg.tar.zst >/dev/null" ;;
    fedora*) build=$BUILD_RPM; ext=rpm
             install="dnf -y -q install /out/*.rpm >/dev/null" ;;
    *)       build=$BUILD_DEB; ext=deb
             install="export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq /out/*.deb >/dev/null" ;;
  esac
  "$CT" run --rm -q -e VER="$VER" -e REL="$rel" \
    -v "$TAR:/src.tar.gz:ro" -v "$tmp:/out" "$img" bash -c "$build"
  pkg=$(ls "$tmp"/*."$ext")
  echo "▸ $d: cài thử $(basename "$pkg")"
  "$CT" run --rm -q -v "$tmp:/out:ro" "$img_check" bash -c "$install && $CHECK"
  mkdir -p "$OUT/$d"
  mv "$pkg" "$OUT/$d/"
  rm -rf "$tmp"
  echo "✓ $d: $OUT/$d/$(basename "$pkg")"
done
