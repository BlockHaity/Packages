# Packages — BlockHaity 软件源

BlockHaity 名下唯一的系统软件源，不再只服务某一个应用。每个应用在
`apps/<app-id>/` 下自带清单与构建脚本，仓库层负责把它们统一打成 deb / rpm /
pacman 包、生成三种包管理器的元数据、生成首页与一键安装脚本，并发布到
`gh-pages`。

当前收录的应用：

| 应用 | 包 |
|---|---|
| [AI-Shikikan](https://github.com/BlockHaity/AI-Shikikan) | `ai-shikikan-worker` → `ai-shikikan-core` → `ai-shikikan-gui` |

- 站点：<https://packages.blockhaity.eu.org>
- GitHub 仓库：`BlockHaity/Packages`（本地目录仍叫 `app-source/`）
- 发布分支：`gh-pages`，由 GitHub Pages 提供，Cloudflare 只做 DNS

## 仓库结构

```
apps/<app-id>/
  app.conf      应用元数据 + 一键安装默认包
  build.sh      该应用自己的取包 / 拆包 / 暂存逻辑
  assets/       图标、desktop 等应用私有资源
lib/
  common.sh     日志、版本规整、架构映射
  packaging.sh  deb / rpm / pacman 通用打包函数
  apps_json.py  合并 apps.json
  render_site.py 生成 install.sh 与 index.html
scripts/
  build-app.sh  构建单个应用
  build-all.sh  构建 apps/ 下全部应用
  build-repo.sh 合并包 → 重建全部仓库元数据 → 生成站点
site/
  index.html    根页面, 只做 Release / Debug 两个源的入口
```

应用之间不共享构建逻辑，只共享打包底座。应用怎么取产物（GitHub Release、
CI artifact、本地目录）完全由 `apps/<app-id>/build.sh` 决定。

## 新增一个应用

1. 建 `apps/<app-id>/`，复制一份 `app.conf`、`build.sh` 和 `assets/`。
2. 在 `app.conf` 里填写：

   | 字段 | 说明 |
   |---|---|
   | `APP_ID` | 必须与目录名一致，只允许小写字母、数字、`.`、`_`、`-` |
   | `APP_NAME` / `APP_SUMMARY` / `APP_DESCRIPTION` | 首页展示 |
   | `APP_HOMEPAGE` | 应用主页 |
   | `APP_LICENSE` / `APP_MAINTAINER` | 包元数据 |
   | `APP_DEB_PACKAGE` / `APP_RPM_PACKAGE` / `APP_PACMAN_PACKAGE` | 一键安装默认包；不支持某格式时留空 |

3. 在 `build.sh` 里实现：解析版本 → 获取产物 → 用 `lib/packaging.sh` 打包。
   约定：

   - 输入环境变量：`DIST`（输出目录）、`WORK_DIR`（临时目录）、`VERSION`
     （可能为空，脚本自行解析最新版本）、`RELEASE_DIR`（可选的本地资产目录）。
   - 所有系统包写入 `$DIST`，文件名遵循各包管理器惯例。
   - 结束时写 `dist/meta/<app-id>.version`，仓库层据此更新首页版本。
   - 包名在整个仓库内唯一；同一 `包名 + 架构` 的新包会替换旧包。
      `build-repo.sh` 只替换同名同架构的包，改包名不会自动清理旧包，确认废弃后
      手动从 `gh-pages` 删除。
   - 可用 `FORMATS="deb rpm pacman"` 只构建部分格式。

4. 本地跑一次 `./scripts/build-app.sh <app-id> <version>` 验证，再提交。
   工作流、首页、安装脚本都会自动发现新应用，无需改仓库层代码。

## 触发与工作流

| 入口 | 行为 |
|---|---|
| `repository_dispatch`（`event_type: release`） | 主仓库发布后触发，`client_payload` 必须带 `app`，可选 `version` |
| `workflow_dispatch` | 手动触发；`app` 留空构建全部应用，`version` 留空则各应用自行解析最新 Release |

`source.yml` 只做触发入口，实际逻辑在可复用的 `build-source.yml`
（`workflow_call`），其他工作流也可以 `uses: ./.github/workflows/build-source.yml`。

每次构建只处理一个应用，但会先取回 `gh-pages` 上已发布的全部包，合并后再重建
全部 apt / rpm / pacman 元数据，所以不会删掉其他应用的包。

### 主仓库如何触发

主仓库 `AI-Shikikan` 的 `release.yml` 中：

```yaml
SOURCE_REPOSITORY: ${{ vars.SOURCE_REPOSITORY || 'BlockHaity/Packages' }}
```

发布完成后通过 API 发送：

```json
{
  "event_type": "release",
  "client_payload": {
    "app": "ai-shikikan",
    "version": "1.0.0-vibe",
    "repository": "BlockHaity/AI-Shikikan"
  }
}
```

跨仓库 `repository_dispatch` 是写操作，`GITHUB_TOKEN` 只作用于当前仓库，必须在
主仓库配置 Secret `PACKAGES_DISPATCH_TOKEN`（有本仓库 `contents: write` 权限的
PAT）。未配置时主仓库发布仍会成功，只是跳过自动触发，可到本仓库 Actions 手动
运行并填 `app` / `version` 重建。

### 仓库变量

| 变量 | 默认值 | 作用 |
|---|---|---|
| `PAGES_URL` | `https://packages.blockhaity.eu.org` | 首页与安装脚本里的对外地址 |
| `SITE_DOMAIN` | `packages.blockhaity.eu.org` | 写入 `gh-pages` 的 CNAME |
| `REPO_ID` | `blockhaity` | apt / dnf / pacman 的仓库 ID |
| `REPO_NAME` | `BlockHaity Packages` | 仓库显示名 |
| `SOURCE_REPOSITORY` | `BlockHaity/Packages`（在主仓库） | 主仓库触发哪个软件源仓库 |

改域名或仓库名时优先改这些变量，不要改脚本。

## 首次部署

1. 创建公开仓库 `BlockHaity/Packages`，把本目录推送上去。
2. 本仓库 Settings → Pages → Source 选择 `gh-pages` 分支。
3. 自定义域名填 `packages.blockhaity.eu.org`。Cloudflare DNS 添加
   `packages` → `blockhaity.github.io` 的 CNAME；建议先关闭代理（灰云），
   等 Pages 证书签发后再按需调整。
4. 主仓库 Settings → Secrets and variables → Actions 新建 Secret
   `PACKAGES_DISPATCH_TOKEN`。
5. 在本仓库 Actions 里运行 `Software Source`，`app` 填 `ai-shikikan`，
   `version` 填主仓库已有的 Release 版本。

`gh-pages` 上的 CNAME 由工作流按 `SITE_DOMAIN` 自动维护，首页、`apps.json`、
`install.sh` 和仓库元数据也全部自动生成，不要手改发布分支。

### 从旧仓库迁移

- 旧 GitHub 仓库 `AI-Shikikan-App-Source` 与旧 Pages 地址
  `blockhaity.github.io/ai-shikikan-app-source` 不再作为发布目标，旧地址不会
  自动跳转，客户端需要改用新地址。
- 本地 `origin` 指向 Gitea 的
  `http://192.168.1.5:3000/blockhaity/packages.git`，GitHub 镜像仓库为
  `BlockHaity/Packages`；本地目录名 `app-source/` 不需要跟着改。
- 首次在新仓库运行时，`gh-pages` 上可能还有旧仓库的包和元数据。工作流会合并
  新包并重建全部索引；确认无误后也可以清空 `gh-pages` 再跑一次全量构建。

## 软件源地址

根页面 <https://packages.blockhaity.eu.org/> 只做入口；正式源和调试源是两套独立
的包管理器配置，仓库 ID 分别为 `blockhaity` 和 `blockhaity-debug`。

### Releases

```text
apt:    deb [trusted=yes] https://packages.blockhaity.eu.org/releases/ stable main
rpm:    https://packages.blockhaity.eu.org/releases/rpm/$basearch
pacman: [blockhaity]
        Server = https://packages.blockhaity.eu.org/releases/pacman/$arch
```

一键添加并安装（把 `<app-id>` 换成 `apps/` 下的目录名）：

```bash
curl -fsSL https://packages.blockhaity.eu.org/releases/install.sh | sudo bash -s -- <app-id>
```

脚本会自动识别 apt / dnf / pacman，并用 `app.conf` 里声明的默认包安装。
仓库未做 GPG 签名：apt 使用 `[trusted=yes]`，dnf 的 `gpgcheck=0`，pacman 使用
`SigLevel = Optional TrustAll`。

## Debug 源

主仓库手动运行 `Debug Build` 时，默认会：

1. 上传 Linux `dotnet` 归档到该次 workflow 的 artifacts；
2. 通过 `PACKAGES_DISPATCH_TOKEN` 向本仓库发送 `debug` dispatch；
3. 本仓库下载该 run 的 Linux 产物，在 `/debug/` 下构建独立的调试源。

调试源地址：

```text
apt:    deb [trusted=yes] https://packages.blockhaity.eu.org/debug/ stable main
rpm:    https://packages.blockhaity.eu.org/debug/rpm/$basearch
pacman: [blockhaity-debug]
        Server = https://packages.blockhaity.eu.org/debug/pacman/$arch
```

一键安装：

```bash
curl -fsSL https://packages.blockhaity.eu.org/debug/install.sh | sudo bash -s -- ai-shikikan
```

- 调试包版本为 `<version>-debug.<run_number>`，仓库 ID 为 `blockhaity-debug`。
- 只更新 `gh-pages` 的 `/debug/` 子目录，不修改稳定源的包和元数据。
- 本仓库需要 Secret `MAIN_REPO_TOKEN`：能读取主仓库 Actions artifacts 的
  Personal Access Token（经典 PAT 的 `repo` 权限即可）。
- 调试包与稳定包同名，安装会覆盖稳定版；测试完成后请重新安装稳定版。
- 主仓库 `Debug Build` 的 `packages` 输入关闭时，只保留 artifacts，不发布调试源。

## 本地构建

```bash
# 1) 构建单个应用；VERSION 留空则取该应用最新 Release
VERSION=1.0.0-vibe ./scripts/build-app.sh ai-shikikan

# 一次构建全部应用（每个应用各自解析或共用给定版本）
./scripts/build-all.sh

# 离线 / 调试：用本地 Release 资产目录（需同时指定 VERSION）
VERSION=1.0.0-vibe RELEASE_DIR=/path/to/release \
  FORMATS="deb rpm pacman" ./scripts/build-app.sh ai-shikikan

# 2) 生成 Releases 源。PUBLIC 建议先放入已有 gh-pages 内容，避免丢掉其他应用
PUBLIC=public/releases PAGES_URL=https://packages.blockhaity.eu.org/releases \
  SITE_DOMAIN='' WRITE_CNAME=0 ./scripts/build-repo.sh

# 根入口页面
cp site/index.html public/index.html

# 3) 本地预览
python3 -m http.server 8000 --directory public
```

需要 `dpkg-dev`、`rpm`、`createrepo-c`、`zstd`、`imagemagick`；pacman 数据库需要
`repo-add`（Arch 本机）或 `docker`（其他系统，使用 `archlinux:latest`）。

## AI-Shikikan 的打包细节

AI-Shikikan 只消费主仓库 Linux `dotnet` 变体：AOT / selfcontained 会把 Core
静态链接进可执行文件，拆不出独立的 `Core.dll`。`apps/ai-shikikan/build.sh`
按 `index.json` 的 `moduleFiles` 拆成：

```
ai-shikikan-gui  →  ai-shikikan-core  →  ai-shikikan-worker
```

| 包 | 内容 | 安装路径 |
|---|---|---|
| `ai-shikikan-worker` | Worker 可执行树 | `/usr/lib/ai-shikikan/worker/` |
| `ai-shikikan-core` | `AIShikikan.Core.dll` | `/usr/lib/ai-shikikan/` |
| `ai-shikikan-gui` | GUI 主体 + 桌面入口 + 图标 | `/usr/lib/ai-shikikan/`、`/usr/bin/ai-shikikan` |

包不自带 .NET 运行时：`ai-shikikan-worker` 声明 `dotnet-runtime-10.0`（Arch 为
`dotnet-runtime`），运行时由系统包管理器安装。

> ⚠️ GitHub 上现存的 `v1.0.0-vibe` 是 2026-10 的旧版，早于 Worker / Core 拆分，
> 归档里没有 `worker/` 与 `AIShikikan.Core.dll`，无法拆成模块包。构建软件源请
> 使用带 `index.json` 的新 Release；`legacy_index.py` 只用于兼容“已有 Core /
> Worker、但还没有 index.json”的过渡版本。
