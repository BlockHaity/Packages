#!/usr/bin/env bash
set -euo pipefail

# 构建单个应用: 调用 apps/<id>/build.sh, 并把版本写入 dist/meta/<id>.version。
#
# 用法: ./scripts/build-app.sh <app-id> [version]
#
# 环境变量:
#   DIST        输出目录, 默认 <repo>/dist
#   WORK_DIR    临时目录, 默认 <repo>/.work
#   FORMATS     传给应用脚本, 默认 "deb rpm pacman"
#   CLEAN_DIST  默认 1; 为 0 时保留 dist 中其他应用的产物
#   RELEASE_DIR 可选, 应用脚本可以用它读取本地 Release 资产

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

APP="${1:-}"
VERSION="${2:-${VERSION:-}}"
[ -n "$APP" ] || die "用法: scripts/build-app.sh <app-id> [version]"
validate_app_id "$APP"

APP_DIR="$ROOT/apps/$APP"
[ -f "$APP_DIR/app.conf" ] || die "应用不存在: apps/$APP/app.conf"
[ -f "$APP_DIR/build.sh" ] || die "应用缺少构建脚本: apps/$APP/build.sh"

DIST="$(abspath "${DIST:-$ROOT/dist}")"
WORK_DIR="$(abspath "${WORK_DIR:-$ROOT/.work}")"
FORMATS="${FORMATS:-deb rpm pacman}"

if [ "${CLEAN_DIST:-1}" = "1" ]; then
    rm -rf "$DIST"
fi
mkdir -p "$DIST" "$WORK_DIR"

info "构建应用: $APP${VERSION:+ @ $VERSION} (格式: $FORMATS)"
REPO_ROOT="$ROOT" \
DIST="$DIST" \
WORK_DIR="$WORK_DIR" \
VERSION="$VERSION" \
FORMATS="$FORMATS" \
    bash "$APP_DIR/build.sh"

mapfile -t packages < <(
    find "$DIST" -maxdepth 1 -type f \
        \( -name '*.deb' -o -name '*.rpm' -o -name '*.pkg.tar.zst' \) \
        | LC_ALL=C sort
)
[ "${#packages[@]}" -gt 0 ] || die "应用 $APP 没有产出任何系统包"
[ -s "$DIST/meta/$APP.version" ] || die "应用 $APP 没有写入 dist/meta/$APP.version"

ok "应用 $APP 构建完成: ${#packages[@]} 个包"
