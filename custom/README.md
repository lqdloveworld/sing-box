# 自定义移动端订阅增强方案说明 (`custom/`)

本目录在不改动上游任何源码文件（`docker_init.sh`、`Dockerfile`、`sing-box.sh` 等保持 100% 原样）的前提下，解决了官方 Docker 版在 **苹果 iOS（Clash Mi / 小火箭）** 和 **安卓手机（Clash Mi / FlClash / CMFA）** 上的订阅与打开失败问题。

## 一、解决了哪些原版问题？

1. **解决苹果 Clash Mi「订阅成功但打开失败 / 秒关」**：
   - 原版 Docker 只生成「模板 1（`/clash`）」，点开启时需要在无代理状态下临时从国内经常被阻断的 `cdn.jsdelivr.net` 下载 17 个大体积规则/数据库文件，且同时加载 `geosite.dat` + 14 个纯文本规则集瞬间超出 **苹果 iOS VPN 扩展 50MB 内存硬上限** 被系统强杀。
   - 增强后：`/clash` 改为**全平台免外链内联单文件版**（节点与精选规则全部内联、内存占用仅 ~15MB、零外部下载依赖），苹果/安卓/电脑全部秒开；同时额外保留 `/clash-mrs`（采用 `testingcf.jsdelivr.net` 国内加速 + `.mrs` 二进制规则集）供进阶使用。
2. **修复原版 `docker_init.sh` 节点生成缺陷**：
   - 自动移除 `grpc-reality` 中非法的空值语法 `flow: ,`，消除移动端严格 YAML 解析器报错。
   - 自动同步主脚本 v1.3.31 修复：将 Argo 隧道下的 `vmess-ws`（Clash 与小火箭）从 `80` 端口无 TLS 升级为 `443 + TLS + SNI`，避免开启强制 HTTPS 后断流。
   - 修复 IPv6 下小火箭 `tuic://` 双重中括号问题，并优化订阅名称显示。
3. **升级 `/auto` 万能订阅链接客户端识别**：
   - 自动识别苹果/安卓 **Clash Mi、FlClash、Clash Meta、Stash、Clash Verge、Shadowrocket（小火箭）、v2rayNG、Sing-box（SFI/SFA/SFM）**，并在 `docker exec -it sing-box cat list` 底部直接输出清晰的手机/电脑一键订阅链接。

---

## 二、部署使用方式（二选一）

### 方式 A（最省心，推荐）：使用自动构建的专属镜像
1. 将本仓库提交并推送到你的 GitHub（`lqdloveworld/sing-box`）。
2. GitHub Actions（`Build Custom Sing-box Image (GHCR)`）会自动构建多架构镜像：`ghcr.io/lqdloveworld/sing-box:latest`。
   - **首次构建完成后**：打开你 GitHub 主页右侧 **Packages -> `sing-box` -> Package settings -> Change visibility -> Public**（设为公开后，任何 VPS 无需登录即可直接拉取）。
3. 在 VPS 的 `docker-compose.yml` 中，把 `image: fscarmen/sb` 改为：
   ```yaml
   image: ghcr.io/lqdloveworld/sing-box:latest
   ```
4. 启动容器并查看订阅链接：
   ```bash
   docker compose pull && docker compose up -d
   docker exec -it sing-box cat list
   ```

### 方式 B（免构建即刻生效）：直接在现有 `fscarmen/sb` 容器上挂载
只需将本仓库的 `custom` 文件夹上传到 VPS 的 `docker-compose.yml` 同级目录，并在 `docker-compose.yml` 中加上两项：
```yaml
services:
  sing-box:
    image: fscarmen/sb
    volumes:
      - ./custom:/sing-box/custom:ro
    entrypoint: ["/bin/bash", "/sing-box/custom/entrypoint.sh"]
```

---

## 三、后续如何同步上游主仓库且不被覆盖？

因为未改动任何上游原有文件：
- **网页端一键同步**：直接在你的 GitHub 仓库页面点击 **Sync fork -> Update branch**，永远不会产生代码冲突，也不会覆盖 `custom/`，且同步后会自动重新构建最新镜像！
- **本地命令行同步**：在 PowerShell 中运行 `./custom/sync-upstream.ps1` 即可一键拉取合并上游并推送。
