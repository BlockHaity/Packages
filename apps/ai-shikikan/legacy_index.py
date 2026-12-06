#!/usr/bin/env python3
"""为没有 index.json 的旧 Release 生成兼容索引。

新 Release 会附带 `index.json`（由主仓库 scripts/gen_index.py 生成）。早期
Release 只有归档，没有索引；这里按 gen_index.py 完全相同的路径规则推导：

    worker/ 下的文件               -> worker
    AIShikikan.Core.dll / 资源     -> core
    其余                           -> gui

仅用于旧版本兼容，不替代主仓库的索引。
"""

from __future__ import annotations

import json
import os
import re
import sys
import tarfile
from pathlib import Path

NAME_RE = re.compile(
    r"^AIShikikan-(?P<version>.+?)-(?P<rid>linux-(?:x64|arm64))-dotnet\.tar\.gz$"
)


def module_for(path: str) -> str:
    p = path.replace("\\", "/")
    if p.startswith("worker/"):
        return "worker"
    name = os.path.basename(p)
    if name == "AIShikikan.Core.dll" or name.startswith("AIShikikan.Core.resources"):
        return "core"
    return "gui"


def members(path: Path) -> list[str]:
    with tarfile.open(path, "r:gz") as tf:
        names = [m.name for m in tf.getmembers() if m.isfile()]
    out = []
    for name in names:
        name = name.replace("\\", "/")
        while name.startswith("./"):
            name = name[2:]
        if name and name not in ("", ".", "/"):
            out.append(name)
    return sorted(out)


def main() -> int:
    if len(sys.argv) != 3:
        print("用法: legacy_index.py <downloads-dir> <out-index.json>", file=sys.stderr)
        return 2
    src, out = Path(sys.argv[1]), Path(sys.argv[2])

    artifacts = []
    for path in sorted(src.iterdir()):
        match = NAME_RE.match(path.name)
        if not match or not path.is_file():
            continue
        files = {"gui": [], "core": [], "worker": []}
        for member in members(path):
            files[module_for(member)].append(member)
        artifacts.append(
            {
                "file": path.name,
                "rid": match.group("rid"),
                "variant": "dotnet",
                "configuration": None,
                "archiveVersion": match.group("version"),
                "moduleFiles": files,
            }
        )

    if not artifacts:
        print(f"没有可推导的 Linux dotnet 归档: {src}", file=sys.stderr)
        return 1

    out.write_text(
        json.dumps(
            {
                "schema": "ai-shikikan.distribution-index/v1",
                "version": artifacts[0]["archiveVersion"],
                "artifacts": artifacts,
            },
            ensure_ascii=False,
            indent=2,
        )
        + "\n",
        encoding="utf-8",
    )
    total = sum(
        len(a["moduleFiles"]["gui"])
        + len(a["moduleFiles"]["core"])
        + len(a["moduleFiles"]["worker"])
        for a in artifacts
    )
    print(f"兼容索引已生成: {out} ({len(artifacts)} 个归档, {total} 个文件)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
