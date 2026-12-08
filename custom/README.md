# 自定义防检测加固与移动端订阅增强方案 (`custom/`)

本目录在**不改动上游任何源码文件、且 100% 保留原版全部 12 种协议与 6 类原有订阅链接**的前提下，针对 **GFW 主动探测/静态指纹防封（不降网速与连接质量）** 以及 **苹果 iOS / 安卓手机端订阅体验** 进行了无侵入增强。

---

## 一、核心优化能力概览

### 1. 抗检测与防封 IP 加固（零网速损耗）
- **保留全部 12 种协议，支持 Compose 分级开关与每协议独立端口**：
  - 在 `docker-compose.yml` 中按“推荐默认开启 / 弱网按需开启 / 默认关闭”三级清晰划分，默认推荐 **`XTLS_REALITY`（8443 直连满速主力，避开宿主机建站 Nginx 443 冲突） + `VLESS_WS`（Argo 零公网端口保底）** 双核组合。
  - 每个协议均支持通过 `PORT_<协议名>` **单独指定独立端口**；若留空不填，系统将基于 `SHA256(UUID + 协议名)` 在 `12000~62000` 区间**自动算出互不相邻的固定离散端口（间隔 $\ge 500$）**，彻底消除原版 `8801, 8802, 8803...` 连续递增端口簇特征，且**重启/升级容器端口永不改变**。
- **彻底解决“100 年 `CN=mozilla.org` 自签证书多端口裸奔”问题**：
  - 废除全网同款脚本硬编码的 `CN=mozilla.org` / `addons.mozilla.org` + `36500` 天固定指纹模板。
  - 默认采用**真实高信誉大厂白名单域名池**（避免编造假域名触发 DPI 明文 SNI 的 `NXDOMAIN` 异常）+ **派生 ~10 年随机有效期（`3400~3800` 天）**，兼容全部 5 大客户端校验，**十年免续期、零后台维护、配合 `./data/cert` 卷持久化重启指纹不变**。
  - 支持随时将自有真证书放入 `./data/cert/custom.crt` 与 `custom.key` 无缝切换为真证书。
- **主动探测回落伪装与服务端安全护栏**：
  - **Reality 去默认特征**：支持自定义同机房低延迟 `REALITY_SNI`，自动派生非空 `REALITY_SHORT_ID`、`GRPC_SERVICE_NAME`，客户端指纹升级为主流 `chrome`，持久化保存自动生成的 Reality 密钥对。
  - **协议回落伪装**：为 `Hysteria2` 自动注入本地 HTTP/3 静态站点 `masquerade`，为 `Trojan` 自动注入本地 Nginx 静态页 `fallback`，主动探测器无密码访问时返回正常网页而非协议报错。
  - **防泄露与出站防呆**：服务端自动阻断 `bittorrent` P2P 流量；关闭 Nginx `autoindex` 目录遍历；修复临时隧道模式 `metrics` 端口绑定 `0.0.0.0` 暴露公网的问题。

### 2. 新增移动端专用订阅（原有全部订阅 100% 保留）
执行 `docker exec -it sing-box cat list` 时，原有的 `/clash`、`/shadowrocket`、`/v2rayn`、`/throne`、`/sing-box`、`/auto` 全部保留且同步应用新端口与新证书指纹，同时额外新增两条手机专用链接：
1. **`Clash 手机订阅`：`https://<域名>/<UUID>/clash-mobile`**
   - 适配苹果 Clash Mi / Stash、安卓 Clash Mi / FlClash / CMFA；
   - 节点与精选分流规则全部单文件内联，零外部规则集下载依赖，iOS 内存占用仅 ~15MB（彻底避开苹果 50MB Network Extension 内存上限闪退问题）；
   - **直连满速优先 + 防心跳特征**：内置 `🛡️ 自动容灾`（`fallback`）优先锁定直连极速节点，仅当直连断联时无缝切入 Argo 保底，杜绝误切慢速 CDN；所有策略组启用 `lazy: true`（闲置锁屏零探测心跳流量）。
2. **`手机自适应订阅`：`https://<域名>/<UUID>/mobile`**
   - 苹果/安卓一链通用：粘贴到 **小火箭（Shadowrocket）** 自动下发增强版 `/shadowrocket-mobile`，粘贴到 **Clash 系列** 自动下发 `/clash-mobile`，粘贴到 **v2rayNG / Hiddify** 自动下发 `/v2rayn`。

---

## 二、协议开启推荐策略

| 级别 | 协议开关 | 推荐设置 | 说明 |
| :--- | :--- | :--- | :--- |
| **第一梯队（主力必开）** | `XTLS_REALITY` | `true`（默认端口 `8443`，无建站亦可改 `443`） | VLESS + TCP + Vision 流控，零双重 TLS 损耗，配合宿主机内核 BBR 跑满带宽，借用真实大站握手无自签证书特征 |
| **第一梯队（保底必开）** | `VLESS_WS` | `true`（走 Argo 隧道） | 仅监听容器本地 `127.0.0.1`，**无需开放任何公网端口**，用于安全下发订阅及极端时期兜底通信 |
| **第二梯队（弱网可选）** | `HYSTERIA2` | 平时 `false`，晚高峰跨国 TCP 严重丢包时改 `true` | 基于 QUIC 强抗丢包；若用 `XTLS_REALITY` 网速已跑满，保持关闭可进一步减少 UDP 端口暴露 |
| **第三梯队（按需备用）** | `TUIC` / `ANYTLS` / `GRPC_REALITY` / `H2_REALITY` / `SHADOWTLS` / `TROJAN` / `SHADOWSOCKS` / `SNELL` / `VMESS_WS` | 默认 `false` | 代码完整保留并享受离散端口与证书去特征加固；多开多暴露，仅在特定客户端有明确需求时单独开启 |

---

## 三、部署、查看防火墙放行端口与订阅链接

### 1. 部署与更新容器
1. 参考 `custom/docker-compose.yml` 在服务器上创建 `docker-compose.yml`，填写 `SERVER_IP`、`UUID`、`ARGO_DOMAIN`、`ARGO_AUTH` 及所需协议开关。
2. 拉取最新镜像并启动：
   ```bash
   docker compose pull && docker compose up -d
   ```

### 2. 查看防火墙 / 云厂商安全组需要放行的端口（重点）
无论你在 `docker-compose.yml` 中是手动填了端口，还是**留空交由系统自动分配离散端口**，安装完成后只需执行：
```bash
docker exec -it sing-box cat ports
```
即可看到从实际生效配置中提取的精确端口与 `TCP`/`UDP` 类型清单及一键放行命令：
```text
==================== 防火墙 / 云安全组放行清单 ====================
已启用协议         公网端口    传输协议    云安全组 / 防火墙操作
-------------------------------------------------------------------
xtls-reality       8443        TCP         ✅ 必须放行 入站 TCP 8443
hysteria2          28419       UDP         ✅ 必须放行 入站 UDP 28419
vless-ws-tls       (Argo隧道)  内部回源    🔒 无需开放任何公网端口
nginx (本地反代)   8800        127.0.0.1   🚫 仅本地监听，严禁公网放行
-------------------------------------------------------------------
宿主机防火墙一键放行参考命令:
  UFW     : ufw allow 8443/tcp && ufw allow 28419/udp
  iptables: iptables -I INPUT -p tcp --dport 8443 -j ACCEPT && ...
===================================================================
```
> **说明**：留空自动生成的离散端口由 `UUID + 协议名` 确定性计算得出——只要 `UUID` 不变，后续升级镜像、重建容器或重启服务器，**端口号永远固定不变**，云安全组只需首次放行一次。

### 3. 查看全部客户端与手机订阅链接
```bash
docker exec -it sing-box cat list
```
（容器启动日志 `docker logs sing-box` 末尾也会直接输出完整的订阅链接与防火墙放行清单。）

---

## 四、环境变量配置速查表

| 变量名 | 默认行为（留空时） | 用途说明 |
| :--- | :--- | :--- |
| `SERVER_IP` | 必填 | 服务器公网 IPv4 或 IPv6 地址 |
| `UUID` | 首次自动随机生成并持久化 | 节点认证 UUID 与订阅路径凭据（勿将生产环境真实 UUID 提交到公开仓库） |
| `NODE_NAME` | `sing-box` | 节点显示名称前缀 |
| `CDN` | `openai.com`（上游原版默认） | Cloudflare 优选域名或 IP（仅用于 `VLESS_WS` / `VMESS_WS` 节点连接地址；留空自动使用上游 `docker_init.sh` 默认值，不受 `REALITY_SNI` / `TLS_SNI` 域名池影响） |
| `PORT_NGINX` | `8800` | 本地 Nginx 监听端口（仅绑 `127.0.0.1` 供 Argo 回源，严禁公网放行；**若使用 Cloudflare 后台配置的 Argo Token，必须与 CF 后台设置的回源端口一致**） |
| `ARGO_DOMAIN` / `ARGO_AUTH` | 留空走 TryCloudflare 临时隧道 | 强烈建议配置固定 Argo 子域名与 Token / JSON / CF API Token |
| `PORT_XTLS_REALITY` 等 10 个 `PORT_<协议>` | 按 `UUID` 确定性派生离散端口 | 单独指定各公网协议端口：`PORT_XTLS_REALITY`、`PORT_HYSTERIA2`、`PORT_TUIC`、`PORT_ANYTLS`、`PORT_GRPC_REALITY`、`PORT_H2_REALITY`、`PORT_SHADOWTLS`、`PORT_TROJAN`、`PORT_SHADOWSOCKS`、`PORT_SNELL` |
| `REALITY_SNI` | 按 `UUID` 从 16 个大厂真实域名池选取 | Reality 与 ShadowTLS 借用握手域名；推荐手动填与 VPS 同区域低延迟（ping < 5ms）且支持 TLS1.3+H2 的大站 |
| `TLS_SNI` | 按 `UUID` 从大厂真实域名池选取 | `Hysteria2` / `TUIC` / `Trojan` / `AnyTLS` 证书与客户端明文 SNI 域名 |
| `REALITY_PRIVATE` | 首次自动生成并持久化到 `./data/cert` | Reality X25519 私钥（挂载卷后留空也不会因容器重建而改变公钥） |
| `REALITY_SHORT_ID` | 按 `UUID` 派生 8 位十六进制 | Reality `short_id`（2~16 位偶数长度 hex，消除原版空值特征） |
| `REALITY_FP` | `chrome` | 客户端 uTLS 指纹（可选 `chrome`、`firefox`、`safari`、`ios`、`edge`） |
| `GRPC_SERVICE_NAME` | 按 `UUID` 派生 `svcXXXXXX` | `GRPC_REALITY` 的 `serviceName`，替换原版固定的 `grpc` 字符串 |

### 可选进阶：挂载自有真实域名证书
如果你希望为 `Hysteria2` / `TUIC` / `Trojan` / `AnyTLS` 使用你自己域名的真实 CA 证书（提示：建议通过 DNS-01 申请通配符证书 `*.example.com`，不要添加指向 VPS 真实 IP 的公开 DNS `A` 记录，以防通过公开 CT 日志反查 IP）：
1. 将证书链与私钥分别命名为 `custom.crt` 和 `custom.key`，放入宿主机 `./data/cert/` 目录；
2. 重启容器（`docker compose restart`），脚本会自动加载该证书并提取域名（也可显式指定 `TLS_SNI=sub.example.com`）。

---

## 五、本地自检与后续零冲突同步上游

- **运行端到端自动化验证脚本**：
  ```bash
  bash ./custom/test_enhance.sh
  ```
- **同步上游 `fscarmen/sing-box` 更新**：
  因为未修改上游任何源码文件，直接在 GitHub 网页点击 **Sync fork -> Update branch**，或在本地运行 PowerShell 脚本 `./custom/sync-upstream.ps1`，即可零冲突合并上游更新并自动触发 GitHub Actions 构建最新镜像 `ghcr.io/lqdloveworld/sing-box:latest`。
