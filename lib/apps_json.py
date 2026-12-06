#!/usr/bin/env python3
"""把本次构建的应用版本合并进仓库已有的 apps.json。

输入是 build-repo.sh 收集的 TSV（每个 apps/<id>/app.conf 一行）：
    id  name  summary  description  homepage  deb_pkg  rpm_pkg  pacman_pkg

已发布应用但本次未构建时，版本沿用旧 apps.json；已删除的 manifest 会自动从
apps.json 中消失。
"""

import argparse
import json
from datetime import datetime, timezone
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--tsv", required=True)
    parser.add_argument("--dist", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--repo-id", required=True)
    parser.add_argument("--repo-name", required=True)
    parser.add_argument("--pages-url", required=True)
    args = parser.parse_args()

    out = Path(args.out)
    existing: dict[str, dict] = {}
    if out.exists():
        try:
            data = json.loads(out.read_text(encoding="utf-8"))
            existing = {a["id"]: a for a in data.get("apps", []) if "id" in a}
        except (OSError, json.JSONDecodeError, KeyError, TypeError):
            existing = {}

    apps: list[dict] = []
    for raw in Path(args.tsv).read_text(encoding="utf-8").splitlines():
        if not raw.strip():
            continue
        fields = raw.split("\t")
        if len(fields) != 8:
            raise SystemExit(f"app.conf 收集结果字段数不正确: {raw!r}")
        app_id, name, summary, description, homepage, deb, rpm, pacman = fields

        version = ""
        version_file = Path(args.dist) / "meta" / f"{app_id}.version"
        if version_file.is_file():
            version = version_file.read_text(encoding="utf-8").strip()
        if not version:
            version = str(existing.get(app_id, {}).get("version", "")).strip()
        if not version:
            # 还没有任何一次成功构建，不把空版本应用挂到首页。
            continue

        apps.append(
            {
                "id": app_id,
                "name": name or app_id,
                "version": version,
                "summary": summary,
                "description": description,
                "homepage": homepage,
                "packages": {
                    "deb": deb or None,
                    "rpm": rpm or None,
                    "pacman": pacman or None,
                },
            }
        )

    apps.sort(key=lambda item: (item["name"].lower(), item["id"]))
    payload = {
        "repo": {
            "id": args.repo_id,
            "name": args.repo_name,
            "url": args.pages_url.rstrip("/"),
            "generated": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        },
        "apps": apps,
    }

    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(
        json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print(f"apps.json: {len(apps)} 个应用")


if __name__ == "__main__":
    main()
