#!/usr/bin/env python3
"""根据 apps.json 生成通用安装脚本和软件源首页。

生成物不包含任何应用专属逻辑：新增应用只需在 apps/<id>/ 下提供
app.conf 与 build.sh，然后重新运行 build-repo.sh。
"""

import argparse
import html
import json
import shlex
from pathlib import Path
from string import Template


def shell_quote(value: str) -> str:
    return shlex.quote(value or "")


def render_install_sh(repo: dict, apps: list[dict]) -> str:
    pages_url = repo["url"].rstrip("/")
    repo_id = repo["id"]
    repo_name = repo["name"]

    app_lines = []
    case_lines = []
    for app in apps:
        app_id = app["id"]
        label = app["name"]
        packages = app.get("packages") or {}
        app_lines.append(
            f"    printf '  %-16s %s\\n' {shell_quote(app_id)} {shell_quote(label)} >&2"
        )
        case_lines.append(
            "\n".join(
                [
                    f"    {shell_quote(app_id)})",
                    f"        DEB_PACKAGE={shell_quote(packages.get('deb') or '')}",
                    f"        RPM_PACKAGE={shell_quote(packages.get('rpm') or '')}",
                    f"        PACMAN_PACKAGE={shell_quote(packages.get('pacman') or '')}",
                    f"        APP_LABEL={shell_quote(label)}",
                    "        ;;",
                ]
            )
        )

    if not app_lines:
        app_lines = ["    printf '  (还没有已发布的应用)\\n' >&2"]

    body = f"""#!/usr/bin/env bash
set -euo pipefail

# {repo_name} 一键安装脚本（自动识别 apt / dnf / pacman）
# 用法: curl -fsSL {pages_url}/install.sh | sudo bash -s -- <应用ID>

PAGES_URL={shell_quote(pages_url)}
REPO_ID={shell_quote(repo_id)}
REPO_NAME={shell_quote(repo_name)}

usage() {{
    cat >&2 <<'USAGE'
用法: install.sh <应用ID>

可用应用:
USAGE
{chr(10).join(app_lines)}
    echo "示例: curl -fsSL ${{PAGES_URL}}/install.sh | sudo bash -s -- ai-shikikan" >&2
    exit 1
}}

if [ "$#" -eq 0 ]; then
    usage
fi

APP="$1"
DEB_PACKAGE=''
RPM_PACKAGE=''
PACMAN_PACKAGE=''
APP_LABEL=''

case "$APP" in
{chr(10).join(case_lines)}
    *)
        echo "未知应用: $APP" >&2
        usage
        ;;
esac

if [ "$(id -u)" -ne 0 ]; then
    echo "请以 root 运行: curl -fsSL ${{PAGES_URL}}/install.sh | sudo bash -s -- $APP" >&2
    exit 1
fi

if command -v apt-get >/dev/null 2>&1; then
    [ -n "$DEB_PACKAGE" ] || {{ echo "$APP 未提供 deb 包" >&2; exit 1; }}
    echo "== Debian / Ubuntu: $APP_LABEL =="
    mkdir -p /etc/apt/sources.list.d
    printf 'deb [trusted=yes] %s/ stable main\\n' "$PAGES_URL" > "/etc/apt/sources.list.d/${{REPO_ID}}.list"
    apt-get update
    apt-get install -y "$DEB_PACKAGE"
elif command -v dnf >/dev/null 2>&1; then
    [ -n "$RPM_PACKAGE" ] || {{ echo "$APP 未提供 rpm 包" >&2; exit 1; }}
    echo "== Fedora / RHEL: $APP_LABEL =="
    cat > "/etc/yum.repos.d/${{REPO_ID}}.repo" <<REPO
[${{REPO_ID}}]
name=${{REPO_NAME}}
baseurl=${{PAGES_URL}}/rpm/\\$basearch
enabled=1
gpgcheck=0
REPO
    dnf install -y "$RPM_PACKAGE"
elif command -v pacman >/dev/null 2>&1; then
    [ -n "$PACMAN_PACKAGE" ] || {{ echo "$APP 未提供 pacman 包" >&2; exit 1; }}
    echo "== Arch Linux / Manjaro: $APP_LABEL =="
    arch="$(uname -m)"
    if ! grep -qE "^\\[${{REPO_ID}}\\]" /etc/pacman.conf; then
        printf '\\n[%s]\\nSigLevel = Optional TrustAll\\nServer = %s/pacman/%s\\n' \\
            "$REPO_ID" "$PAGES_URL" "$arch" >> /etc/pacman.conf
    fi
    pacman -Sy --noconfirm "$PACMAN_PACKAGE"
else
    echo "未识别的包管理器，请手动添加软件源（见 ${{PAGES_URL}}/）" >&2
    exit 1
fi

echo "安装完成: $APP_LABEL ($APP)"
"""
    return body


def render_index_html(repo: dict, apps: list[dict]) -> str:
    pages_url = repo["url"].rstrip("/")
    repo_id = repo["id"]
    repo_name = html.escape(repo["name"])
    generated = html.escape(repo.get("generated", ""))

    cards = []
    for app in apps:
        packages = app.get("packages") or {}
        pkg_bits = []
        for manager, label in (("deb", "deb"), ("rpm", "rpm"), ("pacman", "pacman")):
            package = packages.get(manager)
            if package:
                pkg_bits.append(f"{label} <code>{html.escape(package)}</code>")
        pkg_line = " · ".join(pkg_bits) if pkg_bits else "暂未提供系统包"
        homepage = app.get("homepage") or ""
        homepage_html = (
            f'<a href="{html.escape(homepage, quote=True)}">主页</a>'
            if homepage
            else ""
        )
        install_cmd = (
            f"curl -fsSL {pages_url}/install.sh "
            f"| sudo bash -s -- {html.escape(app['id'])}"
        )
        cards.append(
            f"""<article class="app">
  <div class="app-head">
    <h2>{html.escape(app["name"])}</h2>
    <span class="version">v{html.escape(app["version"])}</span>
  </div>
  <p class="summary">{html.escape(app.get("summary", ""))}</p>
  <pre>{install_cmd}</pre>
  <p class="packages">{pkg_line}</p>
  <p class="links">{homepage_html}</p>
</article>"""
        )

    if not cards:
        cards_html = '<p class="empty">仓库中还没有已发布的应用。</p>'
    else:
        cards_html = "\n".join(cards)

    template = Template(
        """<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$repo_name</title>
<style>
:root {
  color-scheme: light dark;
  --bg: #f6f7f9;
  --card: #ffffff;
  --text: #17181c;
  --muted: #60646c;
  --line: #e3e5e9;
  --accent: #3b5bdb;
  --code: #f0f1f4;
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #141518;
    --card: #1d1f24;
    --text: #eceef2;
    --muted: #a1a7b3;
    --line: #2d3038;
    --accent: #8da2fa;
    --code: #262931;
  }
}
* { box-sizing: border-box; }
body {
  margin: 0;
  background: var(--bg);
  color: var(--text);
  font: 15px/1.65 system-ui, -apple-system, "Segoe UI", "Noto Sans SC", sans-serif;
}
main { max-width: 880px; margin: 0 auto; padding: 48px 20px 64px; }
header { margin-bottom: 32px; }
h1 { margin: 0 0 8px; font-size: 30px; letter-spacing: -0.01em; }
.lead { margin: 0; color: var(--muted); }
.lead code { color: var(--text); }
h2 { margin: 0; font-size: 19px; }
.apps { display: grid; gap: 16px; margin: 28px 0 40px; }
.app {
  background: var(--card);
  border: 1px solid var(--line);
  border-radius: 12px;
  padding: 18px 20px;
}
.app-head { display: flex; align-items: center; gap: 10px; }
.version {
  border: 1px solid var(--line);
  border-radius: 999px;
  color: var(--muted);
  font-size: 12px;
  padding: 1px 9px;
}
.summary { margin: 8px 0 12px; color: var(--muted); }
pre {
  margin: 0;
  padding: 11px 13px;
  overflow: auto;
  background: var(--code);
  border-radius: 8px;
  font: 13px/1.5 ui-monospace, "SFMono-Regular", Consolas, monospace;
}
.packages { margin: 10px 0 0; color: var(--muted); font-size: 13px; }
.links { margin: 6px 0 0; font-size: 13px; }
a { color: var(--accent); }
h3 { margin: 30px 0 10px; font-size: 17px; }
.note { color: var(--muted); font-size: 13px; }
.empty { color: var(--muted); }
footer {
  margin-top: 44px;
  padding-top: 18px;
  border-top: 1px solid var(--line);
  color: var(--muted);
  font-size: 12px;
}
code { font-family: ui-monospace, "SFMono-Regular", Consolas, monospace; }
</style>
</head>
<body>
<main>
<header>
  <h1>$repo_name</h1>
  <p class="lead">个人软件源 · <code>$pages_url</code> · 收录 $app_count 个应用</p>
</header>
<div class="apps">
$cards
</div>
<h3>手动添加软件源</h3>
<p class="note">仓库 ID：<code>$repo_id</code>。仓库未做 GPG 签名，apt 使用 <code>[trusted=yes]</code>，dnf/pacman 关闭校验。</p>
<h3>Debian / Ubuntu</h3>
<pre>echo "deb [trusted=yes] $pages_url/ stable main" | sudo tee /etc/apt/sources.list.d/$repo_id.list
sudo apt update
sudo apt install &lt;包名&gt;</pre>
<h3>Fedora / RHEL</h3>
<pre>[$repo_id]
name=$repo_name
baseurl=$pages_url/rpm/$$basearch
enabled=1
gpgcheck=0</pre>
<h3>Arch Linux / Manjaro</h3>
<pre>[$repo_id]
SigLevel = Optional TrustAll
Server = $pages_url/pacman/$$arch</pre>
<footer>生成时间 $generated · apt / rpm / pacman 元数据由仓库自动生成</footer>
</main>
</body>
</html>
"""
    )

    return template.substitute(
        repo_name=repo_name,
        pages_url=html.escape(pages_url),
        repo_id=html.escape(repo_id),
        app_count=len(apps),
        cards=cards_html,
        generated=generated,
    )


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--apps-json", required=True)
    parser.add_argument("--out-dir", required=True)
    parser.add_argument("--pages-url", required=True)
    args = parser.parse_args()

    data = json.loads(Path(args.apps_json).read_text(encoding="utf-8"))
    repo = data["repo"]
    repo["url"] = args.pages_url.rstrip("/")
    apps = data.get("apps", [])

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    install_sh = out_dir / "install.sh"
    install_sh.write_text(render_install_sh(repo, apps), encoding="utf-8")
    install_sh.chmod(0o755)

    index_html = out_dir / "index.html"
    index_html.write_text(render_index_html(repo, apps), encoding="utf-8")
    print(f"站点: {index_html} ({len(apps)} 个应用)")


if __name__ == "__main__":
    main()
