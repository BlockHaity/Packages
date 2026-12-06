#!/usr/bin/env bash
# 通用系统包构建函数: 把已暂存的目录树打成 deb / rpm / pacman 包。
# 应用自己的 build.sh 负责取产物、拆模块、摆目录, 本文件不关心应用细节。

if [[ -n "${BH_PACKAGING_SH:-}" ]]; then
    return 0
fi
BH_PACKAGING_SH=1

_BH_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$_BH_LIB_DIR/common.sh"

_pkg_need() {
    [ -n "${1:-}" ] || die "打包参数缺少 $2"
}

# deb_build --tree DIR --name NAME --version VER --arch ARCH --out DIR
#          [--depends "a, b"] [--recommends "c"] [--summary TEXT]
#          [--description TEXT] [--homepage URL] [--maintainer TEXT]
#          [--license MIT] [--copyright FILE] [--section utils] [--priority optional]
deb_build() {
    local tree='' name='' version='' arch='' out='' depends='' recommends=''
    local summary='' description='' homepage='' maintainer='' license='MIT'
    local copyright='' section='utils' priority='optional'

    while [ $# -gt 0 ]; do
        case "$1" in
            --tree)        tree="$2"; shift 2 ;;
            --name)        name="$2"; shift 2 ;;
            --version)     version="$2"; shift 2 ;;
            --arch)        arch="$2"; shift 2 ;;
            --out)         out="$2"; shift 2 ;;
            --depends)     depends="$2"; shift 2 ;;
            --recommends)  recommends="$2"; shift 2 ;;
            --summary)     summary="$2"; shift 2 ;;
            --description) description="$2"; shift 2 ;;
            --homepage)    homepage="$2"; shift 2 ;;
            --maintainer)  maintainer="$2"; shift 2 ;;
            --license)     license="$2"; shift 2 ;;
            --copyright)   copyright="$2"; shift 2 ;;
            --section)     section="$2"; shift 2 ;;
            --priority)    priority="$2"; shift 2 ;;
            *) die "deb_build: 未知参数 $1" ;;
        esac
    done

    _pkg_need "$tree" --tree
    _pkg_need "$name" --name
    _pkg_need "$version" --version
    _pkg_need "$arch" --arch
    _pkg_need "$out" --out
    _pkg_need "$summary" --summary
    [ -d "$tree" ] || die "deb_build: 目录不存在: $tree"
    require_cmd dpkg-deb
    mkdir -p "$out"

    if [ -n "$copyright" ] && [ -f "$copyright" ]; then
        install -Dm644 "$copyright" "$tree/usr/share/doc/$name/copyright"
    fi

    local size
    size="$(du -sk "$tree" | cut -f1)"
    mkdir -p "$tree/DEBIAN"
    {
        echo "Package: $name"
        echo "Version: $version"
        echo "Architecture: $arch"
        echo "Maintainer: ${maintainer:-BlockHaity <blockhaity@users.noreply.github.com>}"
        echo "Installed-Size: $size"
        [ -n "$depends" ]    && echo "Depends: $depends"
        [ -n "$recommends" ] && echo "Recommends: $recommends"
        echo "Section: $section"
        echo "Priority: $priority"
        [ -n "$homepage" ] && echo "Homepage: $homepage"
        printf 'Description: %s\n' "$summary"
        if [ -n "$description" ]; then
            printf '%s\n' "$description" | sed -e 's/^$/./' -e 's/^/ /'
        fi
    } > "$tree/DEBIAN/control"

    dpkg-deb --build --root-owner-group "$tree" \
        "$out/${name}_${version}_${arch}.deb" >/dev/null
    rm -rf "$tree/DEBIAN"
    ok "deb:   ${name}_${version}_${arch}.deb"
}

# rpm_build --tree DIR --name NAME --version VER --arch ARCH --out DIR
#          [--requires "a, b"] [--recommends "c"] [--summary TEXT]
#          [--description TEXT] [--homepage URL] [--maintainer TEXT]
#          [--license MIT]
rpm_build() {
    local tree='' name='' version='' arch='' out='' requires='' recommends=''
    local summary='' description='' homepage='' maintainer='' license='MIT'

    while [ $# -gt 0 ]; do
        case "$1" in
            --tree)        tree="$2"; shift 2 ;;
            --name)        name="$2"; shift 2 ;;
            --version)     version="$2"; shift 2 ;;
            --arch)        arch="$2"; shift 2 ;;
            --out)         out="$2"; shift 2 ;;
            --requires)    requires="$2"; shift 2 ;;
            --recommends)  recommends="$2"; shift 2 ;;
            --summary)     summary="$2"; shift 2 ;;
            --description) description="$2"; shift 2 ;;
            --homepage)    homepage="$2"; shift 2 ;;
            --maintainer)  maintainer="$2"; shift 2 ;;
            --license)     license="$2"; shift 2 ;;
            *) die "rpm_build: 未知参数 $1" ;;
        esac
    done

    _pkg_need "$tree" --tree
    _pkg_need "$name" --name
    _pkg_need "$version" --version
    _pkg_need "$arch" --arch
    _pkg_need "$out" --out
    _pkg_need "$summary" --summary
    [ -d "$tree" ] || die "rpm_build: 目录不存在: $tree"
    [[ "$version" =~ ^[0-9A-Za-z._+]+$ ]] || die "rpm 版本号非法: $version"
    require_cmd rpmbuild
    mkdir -p "$out"

    local rpmbuild="$WORK_DIR/rpmbuild/$name"
    rm -rf "$rpmbuild"
    mkdir -p "$rpmbuild"/{BUILD,BUILDROOT,RPMS,SPECS,SOURCES,SRPMS}
    local spec="$rpmbuild/SPECS/$name.spec"

    {
        cat <<EOF
%global debug_package %{nil}
%undefine _missing_build_ids_terminate_build

Name:     $name
Version:  $version
Release:  1
Summary:  $summary
License:  $license
AutoReqProv: no
EOF
        [ -n "$homepage" ]   && echo "URL:      $homepage"
        [ -n "$maintainer" ] && echo "Packager: $maintainer"
        [ -n "$requires" ]   && echo "Requires: $requires"
        [ -n "$recommends" ] && echo "Recommends: $recommends"
        cat <<EOF

%description
${description:-$summary}

%install
rm -rf %{buildroot}
mkdir -p %{buildroot}
cp -a "$tree"/. %{buildroot}/

%files
EOF
        find "$tree" \( -type f -o -type l \) -printf '/%P\n' | LC_ALL=C sort
    } > "$spec"

    rpmbuild -bb --target "$arch" --define "_topdir $rpmbuild" "$spec" >/dev/null

    local r
    for r in "$rpmbuild"/RPMS/*/*.rpm; do
        [ -e "$r" ] || continue
        cp -f "$r" "$out/"
        ok "rpm:   ${r##*/}"
    done
}

# pacman_build --tree DIR --name NAME --version VER --arch ARCH --out DIR
#              [--depends PKG]... [--summary TEXT] [--description TEXT]
#              [--homepage URL] [--maintainer TEXT] [--license MIT] [--release 1]
pacman_build() {
    local tree='' name='' version='' arch='' out='' summary='' description=''
    local homepage='' maintainer='' license='MIT' release='1'
    local -a depends=()

    while [ $# -gt 0 ]; do
        case "$1" in
            --tree)        tree="$2"; shift 2 ;;
            --name)        name="$2"; shift 2 ;;
            --version)     version="$2"; shift 2 ;;
            --arch)        arch="$2"; shift 2 ;;
            --out)         out="$2"; shift 2 ;;
            --depends)     depends+=("$2"); shift 2 ;;
            --summary)     summary="$2"; shift 2 ;;
            --description) description="$2"; shift 2 ;;
            --homepage)    homepage="$2"; shift 2 ;;
            --maintainer)  maintainer="$2"; shift 2 ;;
            --license)     license="$2"; shift 2 ;;
            --release)     release="$2"; shift 2 ;;
            *) die "pacman_build: 未知参数 $1" ;;
        esac
    done

    _pkg_need "$tree" --tree
    _pkg_need "$name" --name
    _pkg_need "$version" --version
    _pkg_need "$arch" --arch
    _pkg_need "$out" --out
    _pkg_need "$summary" --summary
    [ -d "$tree" ] || die "pacman_build: 目录不存在: $tree"
    require_cmd tar zstd
    mkdir -p "$out"

    local size
    size="$(du -sb "$tree" | cut -f1)"
    {
        echo "# Generated by packages/lib/packaging.sh"
        echo "pkgname = $name"
        echo "pkgver = $version-$release"
        echo "pkgdesc = $summary"
        echo "url = $homepage"
        echo "builddate = $(date +%s)"
        echo "packager = ${maintainer:-BlockHaity <blockhaity@users.noreply.github.com>}"
        echo "size = $size"
        echo "arch = $arch"
        echo "license = $license"
        local d
        for d in "${depends[@]}"; do
            [ -n "$d" ] && echo "depend = $d"
        done
    } > "$tree/.PKGINFO"

    # 只打包 .PKGINFO 和顶层目录, 避免 tar 里出现 "./" 前缀。
    local -a entries=()
    local entry
    while IFS= read -r entry; do
        entries+=("$entry")
    done < <(cd "$tree" && find . -mindepth 1 -maxdepth 1 ! -name .PKGINFO -printf '%P\n' | LC_ALL=C sort)

    tar --zstd -cf "$out/${name}-${version}-${release}-${arch}.pkg.tar.zst" \
        -C "$tree" .PKGINFO "${entries[@]}"
    rm -f "$tree/.PKGINFO"
    ok "pacman: ${name}-${version}-${release}-${arch}.pkg.tar.zst"
}
