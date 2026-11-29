# 自定义移动端订阅增强方案说明 (`custom/`)

本目录在**不改动上游任何源码文件、且 100% 保留原版全部订阅链接与内容**的前提下，单独新增了支持**苹果 iOS / 安卓手机（Clash 与小火箭）**的专用订阅链接。

## 一、新增了什么订阅链接？

执行 `docker exec -it sing-box cat list` 时，**原有的 `/clash`、`/shadowrocket`、`/v2rayn`、`/throne`、`/sing-box`、`/auto` 全部原封不动保留**（电脑端 Clash Verge 可继续用原来的 `/clash`），同时会在列表中额外新增两条手机专用链接：

1. **`Clash 手机订阅`: `https://<域名>/<UUID>/clash-mobile`**
   - 专为苹果 Clash Mi / Stash、安卓 Clash Mi / FlClash / CMFA 打造；
   - 将节点与精选分流规则全部内联进单文件，零外部 `cdn.jsdelivr.net` 下载依赖，iOS 内存占用仅 ~15MB（彻底避开苹果 50MB 内存上限闪退问题），同时修复了 `grpc-reality` 空字段和 `vmess-ws` 443 TLS 问题。
2. **`手机自适应订阅`: `https://<域名>/<UUID>/mobile`**
   - 苹果/安卓手机一链通用：粘贴到 **小火箭（Shadowrocket）** 自动下发增强版小火箭节点（`/shadowrocket-mobile`），粘贴到 **苹果/安卓 Clash** 自动下发 `/clash-mobile`，粘贴到 **安卓 v2rayNG** 自动下发 `/v2rayn`。

---

## 二、部署与更新方法

1. 在本地推送更新后，等待 GitHub Actions 构建完成。
2. 服务器 `docker-compose.yml` 中使用：
   ```yaml
   image: ghcr.io/lqdloveworld/sing-box:latest
   ```
3. 拉取并查看订阅：
   ```bash
   docker compose pull && docker compose up -d
   docker exec -it sing-box cat list
   ```

## 三、后续同步上游主仓库

因为未修改原仓库任何文件，直接在 GitHub 网页点击 **Sync fork -> Update branch**（或在本地运行 `./custom/sync-upstream.ps1`）即可零冲突同步并自动重新构建镜像。
