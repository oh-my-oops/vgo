#!/usr/bin/env bash
# Đồng bộ kho oh-my-oops giữa thư mục máy và bucket Cloudflare R2 (https://pkg.ohmyoops.org).
# rclone chạy trong container nên không phải cài lên máy.
#
#   packaging/sync-r2.sh pull <kho>   # tải kho hiện có về (trước khi thêm gói)
#   packaging/sync-r2.sh push <kho>   # đẩy lên: gói trước, chỉ mục sau
#
# Cần biến môi trường, hoặc file ~/.config/oh-my-oops/r2.env (chmod 600):
#   R2_ACCESS_KEY_ID  R2_SECRET_ACCESS_KEY  R2_ENDPOINT (https://<account>.r2.cloudflarestorage.com)
#   R2_BUCKET (mặc định oh-my-oops-packages)
set -euo pipefail

CMD=${1:?pull|push}
DIR=$(realpath -m "${2:?thư mục kho}")
R2_ENV=${R2_ENV_FILE:-$HOME/.config/oh-my-oops/r2.env}
if [[ -z ${R2_ACCESS_KEY_ID:-} && -r $R2_ENV ]]; then
  set -a; . "$R2_ENV"; set +a
fi
: "${R2_ACCESS_KEY_ID:?thiếu R2_ACCESS_KEY_ID}" "${R2_SECRET_ACCESS_KEY:?thiếu R2_SECRET_ACCESS_KEY}"
: "${R2_ENDPOINT:?thiếu R2_ENDPOINT}"
BUCKET=${R2_BUCKET:-oh-my-oops-packages}
CT=$(command -v podman || command -v docker)
mkdir -p "$DIR"

rc() {
  "$CT" run --rm -q -v "$DIR:/data" \
    -e RCLONE_CONFIG_R2_TYPE=s3 -e RCLONE_CONFIG_R2_PROVIDER=Cloudflare \
    -e RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" \
    -e RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" \
    -e RCLONE_CONFIG_R2_ENDPOINT="$R2_ENDPOINT" \
    -e RCLONE_S3_NO_CHECK_BUCKET=true \
    docker.io/rclone/rclone:latest "$@"
}

# Gói có tên theo version, không bao giờ đổi -> cho Cloudflare giữ lâu.
# Chỉ mục (db, Release, repodata, khoá…) đổi mỗi lần phát hành -> không giữ, luôn hỏi lại R2.
PKG_RULES=(--include '*.pkg.tar.zst' --include '*.pkg.tar.zst.sig' --include '*.deb' --include '*.rpm')

case $CMD in
  pull)
    rc sync "r2:$BUCKET" /data
    ;;
  push)
    rc copy /data "r2:$BUCKET" "${PKG_RULES[@]}" --ignore-existing \
      --header-upload 'Cache-Control: public, max-age=31536000, immutable'
    rc copy /data "r2:$BUCKET" --exclude '*.pkg.tar.zst' --exclude '*.pkg.tar.zst.sig' \
      --exclude '*.deb' --exclude '*.rpm' --checksum \
      --header-upload 'Cache-Control: no-cache'
    ;;
  *) echo "pull hoặc push" >&2; exit 1 ;;
esac
