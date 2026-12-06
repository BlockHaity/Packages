#!/usr/bin/env bash
set -euo pipefail

# AI-Shikikan 系统包构建。
#
# 消费主仓库 AI-Shikikan 的 Release: index.json + Linux dotnet 归档, 按
# moduleFiles 拆成 worker / core / gui 三个系统包。全部包格式共用同一棵
# 暂存树, 打包细节由 lib/packaging.sh 提供。
#
# 环境变量 (由 scripts/build-app.sh 传入):
#   DIST        输出目录
#   WORK_DIR    临时目录
#   VERSION     版本号; 留空则取主仓库最新 Release
#   FORMATS     默认 "deb rpm pacman"
#   SOURCE_REPO 覆盖 app.conf 中的发布仓库
#   RELEASE_DIR 可选, 本地 Release 资产目录 (离线/测试用)

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "$APP_DIR/../.." && pwd)}"
# shellcheck source=../../lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=../../lib/packaging.sh
source "$REPO_ROOT/lib/packaging.sh"
# shellcheck source=app.conf
source "$APP_DIR/app.conf"

: "${DIST:?缺少 DIST (由 scripts/build-app.sh 提供)}"
: "${WORK_DIR:?缺少 WORK_DIR (由 scripts/build-app.sh 提供)}"

FORMATS="${FORMATS:-deb rpm pacman}"
SOURCE_REPO="${SOURCE_REPO:-$APP_SOURCE_REPO}"
VERSION="${VERSION:-}"
[ -z "${RELEASE_DIR:-}" ] || RELEASE_DIR="$(abspath "$RELEASE_DIR")"

for f in $FORMATS; do
    case "$f" in
        deb|rpm|pacman) ;;
        *) die "未知包格式 '$f' (合法值: deb / rpm / pacman)" ;;
    esac
done
want() { [[ " $FORMATS " == *" $1 "* ]]; }

require_cmd python3 tar
if [ -z "${RELEASE_DIR:-}" ]; then
    require_cmd curl
fi
if want deb; then
    require_cmd dpkg-deb
fi
if want rpm; then
    require_cmd rpmbuild
fi
if want pacman; then
    require_cmd tar zstd
fi

CURL_AUTH=()
if [ -n "${GITHUB_TOKEN:-}" ]; then
    CURL_AUTH=(-H "Authorization: Bearer $GITHUB_TOKEN")
fi

# ---------- 版本与资产 ----------
build_dir="$WORK_DIR/$APP_ID"
rm -rf "$build_dir"
mkdir -p "$build_dir/downloads"
shopt -s nullglob

if [ -z "$VERSION" ]; then
    [ -z "${RELEASE_DIR:-}" ] || die "使用 RELEASE_DIR 时必须同时指定 VERSION"
    info "解析 $SOURCE_REPO 的最新 Release"
    tag="$(curl -fsSL --retry 3 "${CURL_AUTH[@]}" \
        "https://api.github.com/repos/$SOURCE_REPO/releases/latest" \
        | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])')"
    VERSION="${tag#v}"
fi
VERSION="${VERSION#v}"
normalize_version "$VERSION"

info "版本: $VERSION (deb=$DEB_VER, rpm/pacman=$PVER)"

if [ -n "${RELEASE_DIR:-}" ]; then
    info "使用本地 Release 资产: $RELEASE_DIR"
    [ -d "$RELEASE_DIR" ] || die "[$APP_ID] RELEASE_DIR 不存在: $RELEASE_DIR"
    if [ -f "$RELEASE_DIR/index.json" ]; then
        cp "$RELEASE_DIR/index.json" "$build_dir/downloads/"
    fi
    archives=("$RELEASE_DIR"/AIShikikan-*-linux-*-dotnet.tar.gz)
    [ "${#archives[@]}" -gt 0 ] || die "[$APP_ID] RELEASE_DIR 中没有 Linux dotnet 归档"
    cp "${archives[@]}" "$build_dir/downloads/"
else
    info "下载 Release 资产: $SOURCE_REPO v$VERSION"
    curl -fsSL --retry 3 "${CURL_AUTH[@]}" \
        "https://api.github.com/repos/$SOURCE_REPO/releases/tags/v$VERSION" \
        -o "$build_dir/release.json"
    python3 - "$build_dir/release.json" > "$build_dir/assets.tsv" <<'PY'
import json, sys
release = json.load(open(sys.argv[1], encoding="utf-8"))
found = 0
for asset in release["assets"]:
    name = asset["name"]
    if name == "index.json" or (
        name.startswith("AIShikikan-")
        and name.endswith("-dotnet.tar.gz")
        and "-linux-" in name
    ):
        print(f"{asset['browser_download_url']}\t{name}")
        found += 1
if not found:
    sys.exit("Release 中没有可用的 Linux dotnet 归档")
PY
    while IFS=$'\t' read -r url name; do
        [ -n "$url" ] || continue
        # 资产走 github.com / objects.githubusercontent.com, 公开仓库无需令牌;
        # 带上无关仓库的 token 反而可能被重定向端点拒绝。
        curl -fsSL --retry 3 -o "$build_dir/downloads/$name" "$url"
    done < "$build_dir/assets.tsv"
fi
shopt -u nullglob
ls -lh "$build_dir/downloads"

# 早期 Release 没有 index.json；按归档路径推导模块归属，保证旧版本也能重建。
INDEX="$build_dir/downloads/index.json"
if [ ! -f "$INDEX" ]; then
    warn "[$APP_ID] Release 缺少 index.json, 按归档内路径推导模块文件 (旧版本兼容)"
    python3 "$APP_DIR/legacy_index.py" "$build_dir/downloads" "$INDEX"
fi

# ---------- 拆分模块文件清单 ----------
for rid in linux-x64 linux-arm64; do
    unpack="$build_dir/unpack/$rid"
    lists="$build_dir/lists/$rid"
    mkdir -p "$unpack" "$lists"

    archive="$(find "$build_dir/downloads" -maxdepth 1 -type f \
        -name "*-${rid}-dotnet.tar.gz" -print -quit)"
    [ -n "$archive" ] || die "[$APP_ID] 归档中缺少 $rid 的 dotnet 变体"
    tar xzf "$archive" -C "$unpack"

    python3 - "$INDEX" "$rid" "$lists" <<'PY'
import json, os, sys
index_path, rid, outdir = sys.argv[1], sys.argv[2], sys.argv[3]
index = json.load(open(index_path, encoding="utf-8"))
candidates = [
    a for a in index.get("artifacts", [])
    if a.get("rid") == rid
    and a.get("variant") == "dotnet"
    and a.get("configuration") in (None, "Release")
]
if not candidates:
    sys.exit(f"index.json 中没有 {rid} 的 dotnet 归档")
art = candidates[0]
for mod in ("worker", "core", "gui"):
    files = art.get("moduleFiles", {}).get(mod, [])
    with open(os.path.join(outdir, f"{mod}.list"), "w", encoding="utf-8") as f:
        f.write("\n".join(files))
        if files:
            f.write("\n")
    print(f"  {rid}/{mod}: {len(files)} 个文件 (来自 {art['file']})")
PY

    [ -s "$lists/worker.list" ] \
        || die "[$APP_ID] $rid 归档中没有 worker/ 文件: 该 Release 可能早于 Worker 拆分, 无法生成模块包"
    [ -s "$lists/core.list" ] \
        || die "[$APP_ID] $rid 归档中没有 AIShikikan.Core.dll: 该 Release 可能早于 Core 拆分 (或不是 dotnet 变体), 请使用包含 index.json 的新 Release"
    [ -s "$lists/gui.list" ] \
        || die "[$APP_ID] $rid 归档中没有 GUI 文件"
done

# ---------- 暂存树 ----------
stage_module() {
    local rid="$1" module="$2"
    local unpack="$build_dir/unpack/$rid"
    local tree="$build_dir/tree/$rid/$module"
    local rel

    rm -rf "$tree"
    mkdir -p "$tree/usr/lib/$APP_ID"
    while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        [ -f "$unpack/$rel" ] || die "[$APP_ID] 归档缺少文件: $unpack/$rel"
        local mode=644
        if [ -x "$unpack/$rel" ]; then
            mode=755
        fi
        install -Dm"$mode" "$unpack/$rel" "$tree/usr/lib/$APP_ID/$rel"
    done < "$build_dir/lists/$rid/$module.list"
    find "$tree/usr/lib/$APP_ID" -name '*.pdb' -delete
    chmod 755 "$tree/usr/lib/$APP_ID/$APP_ENTRYPOINT" 2>/dev/null || true
    chmod 755 "$tree/usr/lib/$APP_ID/$APP_WORKER_ENTRYPOINT" 2>/dev/null || true
    printf '%s\n' "$tree"
}

# ---------- 运行时依赖 ----------
# Linux 归档不自带 .NET 运行时, 由系统包管理器安装。
DEB_X11="libx11-6, libxcursor1, libxrandr2, libxrender1, libxext6, libxfixes3, libxi6, libice6, libsm6, libxkbcommon0, libgl1, libglib2.0-0t64 | libglib2.0-0, libfontconfig1, libfreetype6"
DEB_ICU="libicu78 | libicu76 | libicu75 | libicu74 | libicu73 | libicu72 | libicu71 | libicu70 | libicu69 | libicu68 | libicu67 | libicu66"
DEB_RUNTIME="dotnet-runtime-10.0"

RPM_X11="libX11, libXcursor, libXrandr, libXrender, libXext, libXfixes, libXi, libICE, libSM, libxkbcommon, mesa-libGL, glib2, fontconfig, freetype"
RPM_ICU="libicu"
RPM_RUNTIME="dotnet-runtime-10.0"

PAC_X11=("libx11" "libxcursor" "libxrandr" "libxrender" "libxext" "libxfixes" "libxi" "libice" "libsm" "libxkbcommon" "libglvnd" "mesa" "fontconfig" "glib2")
PAC_ICU="icu"
PAC_RUNTIME="dotnet-runtime"

# ---------- 打包 ----------
package_rid() {
    local rid="$1"
    rid_arch "$rid"

    local tree_worker tree_core tree_gui
    tree_worker="$(stage_module "$rid" worker)"
    tree_core="$(stage_module "$rid" core)"
    tree_gui="$(stage_module "$rid" gui)"

    # 桌面入口与图标只属于 gui 包。
    require_cmd convert
    mkdir -p "$tree_gui/usr/bin"
    ln -sf "../lib/$APP_ID/$APP_ENTRYPOINT" "$tree_gui/usr/bin/$APP_BINARY"
    install -Dm644 "$APP_DIR/assets/$APP_BINARY.desktop" \
        "$tree_gui/usr/share/applications/$APP_BINARY.desktop"
    convert "$APP_DIR/assets/logo.jpg" -resize 256x256 "$build_dir/$APP_BINARY.png"
    install -Dm644 "$build_dir/$APP_BINARY.png" \
        "$tree_gui/usr/share/icons/hicolor/256x256/apps/$APP_BINARY.png"

    local summary description
    summary="$APP_SUMMARY"
    description="$APP_DESCRIPTION"

    if want deb; then
        deb_build --tree "$tree_worker" --name "$APP_ID-worker" \
            --version "$DEB_VER" --arch "$DEB_ARCH" --out "$DIST" \
            --depends "$DEB_RUNTIME" --summary "$summary (worker module)" \
            --description "$description" --homepage "$APP_HOMEPAGE" \
            --maintainer "$APP_MAINTAINER" --license "$APP_LICENSE" \
            --copyright "$REPO_ROOT/LICENSE"
        deb_build --tree "$tree_core" --name "$APP_ID-core" \
            --version "$DEB_VER" --arch "$DEB_ARCH" --out "$DIST" \
            --depends "$APP_ID-worker (= $DEB_VER)" --summary "$summary (core module)" \
            --description "$description" --homepage "$APP_HOMEPAGE" \
            --maintainer "$APP_MAINTAINER" --license "$APP_LICENSE" \
            --copyright "$REPO_ROOT/LICENSE"
        deb_build --tree "$tree_gui" --name "$APP_ID-gui" \
            --version "$DEB_VER" --arch "$DEB_ARCH" --out "$DIST" \
            --depends "$APP_ID-core (= $DEB_VER), $DEB_X11" --recommends "$DEB_ICU" \
            --summary "$summary (gui module)" --description "$description" \
            --homepage "$APP_HOMEPAGE" --maintainer "$APP_MAINTAINER" \
            --license "$APP_LICENSE" --copyright "$REPO_ROOT/LICENSE"
    fi

    if want rpm; then
        rpm_build --tree "$tree_worker" --name "$APP_ID-worker" \
            --version "$PVER" --arch "$PKG_ARCH" --out "$DIST" \
            --requires "$RPM_RUNTIME" --summary "$summary (worker module)" \
            --description "$description" --homepage "$APP_HOMEPAGE" \
            --maintainer "$APP_MAINTAINER" --license "$APP_LICENSE"
        rpm_build --tree "$tree_core" --name "$APP_ID-core" \
            --version "$PVER" --arch "$PKG_ARCH" --out "$DIST" \
            --requires "$APP_ID-worker = $PVER" --summary "$summary (core module)" \
            --description "$description" --homepage "$APP_HOMEPAGE" \
            --maintainer "$APP_MAINTAINER" --license "$APP_LICENSE"
        rpm_build --tree "$tree_gui" --name "$APP_ID-gui" \
            --version "$PVER" --arch "$PKG_ARCH" --out "$DIST" \
            --requires "$APP_ID-core = $PVER, $RPM_X11" --recommends "$RPM_ICU" \
            --summary "$summary (gui module)" --description "$description" \
            --homepage "$APP_HOMEPAGE" --maintainer "$APP_MAINTAINER" \
            --license "$APP_LICENSE"
    fi

    if want pacman; then
        local -a args deps
        args=(--tree "$tree_worker" --name "$APP_ID-worker" --version "$PVER" \
              --arch "$PKG_ARCH" --out "$DIST" --summary "$summary (worker module)" \
              --description "$description" --homepage "$APP_HOMEPAGE" \
              --maintainer "$APP_MAINTAINER" --license "$APP_LICENSE")
        deps=("$PAC_RUNTIME")
        for dep in "${deps[@]}"; do args+=(--depends "$dep"); done
        pacman_build "${args[@]}"

        args=(--tree "$tree_core" --name "$APP_ID-core" --version "$PVER" \
              --arch "$PKG_ARCH" --out "$DIST" --summary "$summary (core module)" \
              --description "$description" --homepage "$APP_HOMEPAGE" \
              --maintainer "$APP_MAINTAINER" --license "$APP_LICENSE")
        deps=("$APP_ID-worker")
        for dep in "${deps[@]}"; do args+=(--depends "$dep"); done
        pacman_build "${args[@]}"

        args=(--tree "$tree_gui" --name "$APP_ID-gui" --version "$PVER" \
              --arch "$PKG_ARCH" --out "$DIST" --summary "$summary (gui module)" \
              --description "$description" --homepage "$APP_HOMEPAGE" \
              --maintainer "$APP_MAINTAINER" --license "$APP_LICENSE")
        deps=("$APP_ID-core" "${PAC_X11[@]}" "$PAC_ICU")
        for dep in "${deps[@]}"; do args+=(--depends "$dep"); done
        pacman_build "${args[@]}"
    fi
}

mkdir -p "$DIST" "$build_dir/tree"
for rid in linux-x64 linux-arm64; do
    info "== $rid =="
    package_rid "$rid"
done

mkdir -p "$DIST/meta"
printf '%s\n' "$VERSION" > "$DIST/meta/$APP_ID.version"
ok "[$APP_ID] 包构建完成: $VERSION"
