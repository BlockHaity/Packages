#!/usr/bin/env bash
set -euo pipefail

# 把 dist/ 中的新包合并进已发布的软件源目录, 然后重建全部仓库元数据、
# 首页与一键安装脚本。
#
# 设计要点: gh-pages 是仓库的长期存储。每次只构建一个应用时, 必须先把
# 已有 gh-pages 内容取到 PUBLIC, 再合并新包, 否则会删掉其他应用的包。
#
# 环境变量:
#   DIST         本次构建产物目录 (默认 <repo>/dist)
#   PUBLIC       站点目录 (默认 <repo>/public), 可以是已有的 gh-pages 内容
#   PAGES_URL    对外地址 (默认 https://packages.blockhaity.eu.org)
#   SITE_DOMAIN  CNAME (默认 packages.blockhaity.eu.org)
#   WRITE_CNAME  默认 1; 为 0 时不写 CNAME (debug 子源使用)
#   REPO_ID      apt/dnf/pacman 仓库 ID (默认 blockhaity)
#   REPO_NAME    仓库显示名 (默认 BlockHaity Packages)
#   REPO_ORIGIN  apt Origin (默认 BlockHaity)

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT/lib/common.sh"

DIST="$(abspath "${DIST:-$ROOT/dist}")"
PUBLIC="$(abspath "${PUBLIC:-$ROOT/public}")"
PAGES_URL="${PAGES_URL:-https://packages.blockhaity.eu.org}"
SITE_DOMAIN="${SITE_DOMAIN:-packages.blockhaity.eu.org}"
WRITE_CNAME="${WRITE_CNAME:-1}"
REPO_ID="${REPO_ID:-blockhaity}"
REPO_NAME="${REPO_NAME:-BlockHaity Packages}"
REPO_ORIGIN="${REPO_ORIGIN:-BlockHaity}"
REPO_DESCRIPTION="${REPO_DESCRIPTION:-BlockHaity software packages}"

PAGES_URL="${PAGES_URL%/}"
SITE_DOMAIN="${SITE_DOMAIN#https://}"
SITE_DOMAIN="${SITE_DOMAIN#http://}"
SITE_DOMAIN="${SITE_DOMAIN%/}"
[ -n "$PAGES_URL" ] || die "PAGES_URL 不能为空"
validate_app_id "$REPO_ID"
require_cmd gzip find python3
[ -d "$PUBLIC" ] || mkdir -p "$PUBLIC"
mkdir -p "$PUBLIC"/dists/stable/main/binary-{amd64,arm64}
mkdir -p "$PUBLIC"/{pool/main,rpm,pacman}

info "合并新包: ${DIST:-<空>} -> $PUBLIC"

# ---------- 合并 deb ----------
deb_count=0
if [ -d "$DIST" ]; then
    for deb in "$DIST"/*.deb; do
        [ -e "$deb" ] || continue
        require_cmd dpkg-deb
        pkg="$(dpkg-deb -f "$deb" Package)"
        arch="$(dpkg-deb -f "$deb" Architecture)"
        [ -n "$pkg" ] && [ -n "$arch" ] || die "无法读取 deb 元数据: $deb"
        dest="$PUBLIC/pool/main/$pkg"
        mkdir -p "$dest"
        for old in "$dest"/*.deb; do
            [ -e "$old" ] || continue
            if [ "$(dpkg-deb -f "$old" Architecture)" = "$arch" ]; then
                rm -f "$old"
            fi
        done
        cp -f "$deb" "$dest/"
        ok "合并 deb: ${deb##*/}"
    done
fi
deb_count="$(find "$PUBLIC/pool/main" -type f -name '*.deb' 2>/dev/null | wc -l | tr -d '[:space:]')"
deb_count="${deb_count:-0}"

# ---------- 合并 rpm ----------
if [ -d "$DIST" ]; then
    for rpm in "$DIST"/*.rpm; do
        [ -e "$rpm" ] || continue
        require_cmd rpm
        pkg="$(rpm -qp --qf '%{NAME}' "$rpm" 2>/dev/null)"
        arch="$(rpm -qp --qf '%{ARCH}' "$rpm" 2>/dev/null)"
        [ -n "$pkg" ] && [ -n "$arch" ] || die "无法读取 rpm 元数据: $rpm"
        dest="$PUBLIC/rpm/$arch"
        mkdir -p "$dest"
        for old in "$dest"/*.rpm; do
            [ -e "$old" ] || continue
            if [ "$(rpm -qp --qf '%{NAME}' "$old" 2>/dev/null)" = "$pkg" ]; then
                rm -f "$old"
            fi
        done
        cp -f "$rpm" "$dest/"
        ok "合并 rpm: ${rpm##*/}"
    done
fi
rpm_count="$(find "$PUBLIC/rpm" -type f -name '*.rpm' 2>/dev/null | wc -l | tr -d '[:space:]')"
rpm_count="${rpm_count:-0}"

# ---------- 合并 pacman ----------
pkginfo_field() {
    tar --zstd -xOf "$1" .PKGINFO 2>/dev/null \
        | awk -F' = ' -v key="$2" '$1 == key { print $2; exit }'
}

if [ -d "$DIST" ]; then
    for pkg_file in "$DIST"/*.pkg.tar.zst; do
        [ -e "$pkg_file" ] || continue
        require_cmd tar zstd
        pkg="$(pkginfo_field "$pkg_file" pkgname)"
        arch="$(pkginfo_field "$pkg_file" arch)"
        [ -n "$pkg" ] && [ -n "$arch" ] || die "无法读取 pacman 元数据: $pkg_file"
        dest="$PUBLIC/pacman/$arch"
        mkdir -p "$dest"
        for old in "$dest"/*.pkg.tar.zst; do
            [ -e "$old" ] || continue
            if [ "$(pkginfo_field "$old" pkgname)" = "$pkg" ]; then
                rm -f "$old"
            fi
        done
        cp -f "$pkg_file" "$dest/"
        ok "合并 pacman: ${pkg_file##*/}"
    done
fi
pac_count="$(find "$PUBLIC/pacman" -type f -name '*.pkg.tar.zst' 2>/dev/null | wc -l | tr -d '[:space:]')"
pac_count="${pac_count:-0}"

# 清掉已经空掉的 deb 包目录
find "$PUBLIC/pool/main" -mindepth 1 -maxdepth 1 -type d -empty -delete 2>/dev/null || true

# ---------- apt 元数据 ----------
hash_block() {
    local label="$1" cmd="$2" rel
    shift 2
    echo "$label:"
    for rel in "$@"; do
        [ -f "$PUBLIC/dists/stable/$rel" ] || continue
        printf ' %s %s %s\n' \
            "$(command "$cmd" "$PUBLIC/dists/stable/$rel" | cut -d' ' -f1)" \
            "$(stat -c%s "$PUBLIC/dists/stable/$rel")" "$rel"
    done
}

write_release() {
    local out="$1" archs="$2"
    shift 2
    {
        echo "Origin: $REPO_ORIGIN"
        echo "Label: $REPO_NAME"
        echo "Suite: stable"
        echo "Codename: stable"
        echo "Date: $(date -Ru)"
        echo "Architectures: $archs"
        echo "Components: main"
        echo "Description: $REPO_DESCRIPTION"
        hash_block MD5Sum md5sum "$@"
        hash_block SHA1Sum sha1sum "$@"
        hash_block SHA256Sum sha256sum "$@"
    } > "$out"
}

info "== 生成 apt 源 =="
if [ "$deb_count" -gt 0 ]; then
    require_cmd dpkg-scanpackages
fi
for arch in amd64 arm64; do
    dir="$PUBLIC/dists/stable/main/binary-$arch"
    if [ "$deb_count" -gt 0 ]; then
        ( cd "$PUBLIC" && dpkg-scanpackages --arch "$arch" pool/main /dev/null > "$dir/Packages" )
    else
        : > "$dir/Packages"
    fi
    gzip -9 -n -c "$dir/Packages" > "$dir/Packages.gz"
    write_release "$dir/Release" "$arch" \
        "main/binary-$arch/Packages" "main/binary-$arch/Packages.gz"
done
write_release "$PUBLIC/dists/stable/Release" "amd64 arm64" \
    main/binary-amd64/Packages main/binary-amd64/Packages.gz \
    main/binary-arm64/Packages main/binary-arm64/Packages.gz
ok "apt: dists/stable"

# ---------- rpm 元数据 ----------
info "== 生成 rpm 源 =="
if [ "$rpm_count" -gt 0 ]; then
    require_cmd createrepo_c
    for arch in x86_64 aarch64; do
        dir="$PUBLIC/rpm/$arch"
        mkdir -p "$dir"
        rm -rf "$dir/repodata"
        createrepo_c --quiet "$dir" >/dev/null
        ok "rpm:  rpm/$arch/repodata"
    done
else
    rm -rf "$PUBLIC"/rpm/*/repodata 2>/dev/null || true
    warn "没有任何 rpm 包, 跳过 rpm 元数据"
fi

# ---------- pacman 元数据 ----------
info "== 生成 pacman 源 =="
# 仓库改名或从旧仓库迁移时, 清掉不属于当前 REPO_ID 的旧数据库文件,
# 避免 gh-pages 上残留 ai-shikikan.db 之类的历史文件。
for f in "$PUBLIC"/pacman/*/*; do
    { [ -f "$f" ] || [ -L "$f" ]; } || continue
    base="$(basename "$f")"
    case "$base" in
        "$REPO_ID".db|"$REPO_ID".db.tar.gz|"$REPO_ID".files|"$REPO_ID".files.tar.gz) ;;
        *.db|*.db.tar.gz|*.files|*.files.tar.gz) rm -f "$f" ;;
    esac
done
if [ "$pac_count" -gt 0 ]; then
    if command -v repo-add >/dev/null 2>&1; then
        repo_add_mode=native
    elif command -v docker >/dev/null 2>&1; then
        repo_add_mode=docker
    else
        die "缺少 repo-add 或 docker, 无法生成 pacman 数据库"
    fi
    for arch in x86_64 aarch64; do
        dir="$PUBLIC/pacman/$arch"
        mkdir -p "$dir"
        compgen -G "$dir/*.pkg.tar.zst" >/dev/null || continue
        rm -f "$dir/$REPO_ID.db" "$dir/$REPO_ID.db.tar.gz" \
              "$dir/$REPO_ID.files" "$dir/$REPO_ID.files.tar.gz"
        if [ "$repo_add_mode" = native ]; then
            ( cd "$dir" && repo-add --quiet "$REPO_ID.db.tar.gz" ./*.pkg.tar.zst )
        else
            docker run --rm -v "$dir:/repo" -w /repo archlinux:latest \
                bash -c "repo-add --quiet '$REPO_ID.db.tar.gz' ./*.pkg.tar.zst"
        fi
        ok "pacman: pacman/$arch/$REPO_ID.db.tar.gz"
    done
else
    rm -f "$PUBLIC/pacman"/*/"$REPO_ID.db" "$PUBLIC/pacman"/*/"$REPO_ID.db.tar.gz" \
          "$PUBLIC/pacman"/*/"$REPO_ID.files" "$PUBLIC/pacman"/*/"$REPO_ID.files.tar.gz" \
          2>/dev/null || true
    warn "没有任何 pacman 包, 跳过 pacman 数据库"
fi

# ---------- 应用清单 ----------
info "== 生成 apps.json 与首页 =="
APP_TSV="$(mktemp)"
cleanup() { rm -f "$APP_TSV"; }
trap cleanup EXIT

collect_apps_tsv() {
    local app_dir conf id
    for app_dir in "$ROOT"/apps/*/; do
        [ -d "$app_dir" ] || continue
        conf="${app_dir}app.conf"
        [ -f "$conf" ] || continue
        id="$(basename "$app_dir")"
        validate_app_id "$id"
        (
            APP_ID='' APP_NAME='' APP_SUMMARY='' APP_DESCRIPTION=''
            APP_HOMEPAGE='' APP_DEB_PACKAGE='' APP_RPM_PACKAGE=''
            APP_PACMAN_PACKAGE=''
            # shellcheck disable=SC1090
            source "$conf"
            [ "$APP_ID" = "$id" ] || die "apps/$id/app.conf 的 APP_ID 必须是 '$id'"
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
                "$id" \
                "$(one_line "$APP_NAME")" \
                "$(one_line "$APP_SUMMARY")" \
                "$(one_line "$APP_DESCRIPTION")" \
                "$(one_line "$APP_HOMEPAGE")" \
                "$(one_line "$APP_DEB_PACKAGE")" \
                "$(one_line "$APP_RPM_PACKAGE")" \
                "$(one_line "$APP_PACMAN_PACKAGE")"
        )
    done
}
collect_apps_tsv > "$APP_TSV"

python3 "$ROOT/lib/apps_json.py" \
    --tsv "$APP_TSV" \
    --dist "$DIST" \
    --out "$PUBLIC/apps.json" \
    --repo-id "$REPO_ID" \
    --repo-name "$REPO_NAME" \
    --pages-url "$PAGES_URL"

python3 "$ROOT/lib/render_site.py" \
    --apps-json "$PUBLIC/apps.json" \
    --out-dir "$PUBLIC" \
    --pages-url "$PAGES_URL"

# ---------- Pages 配置 ----------
if [ "$WRITE_CNAME" = "1" ] && [ -n "$SITE_DOMAIN" ]; then
    printf '%s\n' "$SITE_DOMAIN" > "$PUBLIC/CNAME"
else
    rm -f "$PUBLIC/CNAME"
fi
: > "$PUBLIC/.nojekyll"

echo
ok "软件源已生成: $PUBLIC"
info "页面: $PAGES_URL"
info "统计: deb=$deb_count, rpm=$rpm_count, pacman=$pac_count"
