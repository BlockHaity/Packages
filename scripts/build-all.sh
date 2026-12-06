#!/usr/bin/env bash
set -euo pipefail

# 依次构建 apps/ 下的全部应用。
# 用法: ./scripts/build-all.sh [version]
# version 留空时, 每个应用各自解析最新 Release。

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

VERSION="${1:-${VERSION:-}}"
mapfile -t apps < <(
    find "$ROOT/apps" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | LC_ALL=C sort
)
[ "${#apps[@]}" -gt 0 ] || die "apps/ 下没有任何应用"

info "构建全部应用: ${apps[*]}"
first=1
built=0
for app in "${apps[@]}"; do
    [ -f "$ROOT/apps/$app/app.conf" ] || continue
    if [ "$first" -eq 1 ]; then
        CLEAN_DIST=1 "$ROOT/scripts/build-app.sh" "$app" "$VERSION"
        first=0
    else
        CLEAN_DIST=0 "$ROOT/scripts/build-app.sh" "$app" "$VERSION"
    fi
    built=$((built + 1))
done

[ "$built" -gt 0 ] || die "apps/ 下没有可构建的应用 (缺少 app.conf)"
ok "全部应用构建完成"
