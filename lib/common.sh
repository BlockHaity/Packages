#!/usr/bin/env bash
# 通用 shell 工具: 日志、路径、版本规整、架构映射。
# 本文件只被 source, 不直接执行。

if [[ -n "${BH_COMMON_SH:-}" ]]; then
    return 0
fi
BH_COMMON_SH=1

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; NC='\033[0m'

info() { printf '%b[INFO]%b %s\n' "$CYAN" "$NC" "$*"; }
ok()   { printf '%b[OK]%b %s\n' "$GREEN" "$NC" "$*"; }
warn() { printf '%b[WARN]%b %s\n' "$YELLOW" "$NC" "$*" >&2; }
err()  { printf '%b[ERROR]%b %s\n' "$RED" "$NC" "$*" >&2; }
die()  { err "$*"; exit 1; }

# 检查命令是否存在, 缺失时一次性报错。
require_cmd() {
    local c
    for c in "$@"; do
        command -v "$c" >/dev/null 2>&1 || die "缺少命令: $c"
    done
}

# 相对路径按当前目录展开成绝对路径 (不要求路径已存在)。
abspath() {
    realpath -m -- "$1"
}

# 由 RID 推导各包管理器使用的架构名, 结果写入 DEB_ARCH / PKG_ARCH。
# shellcheck disable=SC2034  # 结果由调用方在同一 shell 中读取
rid_arch() {
    case "${1:-}" in
        linux-x64)   DEB_ARCH=amd64; PKG_ARCH=x86_64 ;;
        linux-arm64) DEB_ARCH=arm64; PKG_ARCH=aarch64 ;;
        *) die "不支持的 RID '${1:-}' (只支持 linux-x64 / linux-arm64)" ;;
    esac
}

# 规整版本号: deb 不能用 '_', rpm/pacman 不能用 '-'。
# 结果写入 VERSION / DEB_VER / PVER。
normalize_version() {
    VERSION="${1:-}"
    [ -n "$VERSION" ] || die "版本号为空"
    DEB_VER="${VERSION//-/\~}"
    PVER="${VERSION//-/_}"
    [[ "$DEB_VER" =~ ^[0-9A-Za-z.+~:-]+$ ]] || die "非法 deb 版本号: $DEB_VER"
    [[ "$PVER" =~ ^[0-9A-Za-z._+]+$ ]]      || die "非法 rpm/pacman 版本号: $PVER"
}

# 应用 ID 会出现在包名、仓库配置段和 URL 中, 只允许保守字符集。
validate_app_id() {
    [[ "${1:-}" =~ ^[a-z0-9][a-z0-9._-]*$ ]] \
        || die "非法应用 ID '${1:-}' (只允许小写字母、数字、点、下划线、连字符)"
}

# 把字段压成单行, 供 TSV / 页面使用。
one_line() {
    printf '%s' "${1:-}" | tr '\t\n' '  '
}
