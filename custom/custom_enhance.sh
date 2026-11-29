#!/usr/bin/env bash
set -e

WORK_DIR="${WORK_DIR:-/sing-box}"
SUB_DIR="${WORK_DIR}/subscribe"
CUSTOM_DIR="${CUSTOM_DIR:-${WORK_DIR}/custom}"
NGINX_CONF_FILE="${NGINX_CONF_FILE:-/etc/nginx/nginx.conf}"

echo "[custom] 正在优化移动端 Clash (iOS/Android) 与 Shadowrocket 订阅配置..."

# 1. 提取当前实际的订阅根地址 (兼容固定 Argo 域名和临时 TryCloudflare 隧道)
BASE_SUB_URL=""
if [ -s "${SUB_DIR}/qr" ]; then
  BASE_SUB_URL=$(grep -Eo 'https?://[^[:space:]"'"'"']+/auto' "${SUB_DIR}/qr" | head -n1 | sed 's#/auto$##')
fi
ACTUAL_ARGO_DOMAIN=""
if [ -n "$BASE_SUB_URL" ]; then
  ACTUAL_ARGO_DOMAIN=$(sed -E 's#^https?://([^/]+)/.*#\1#' <<< "$BASE_SUB_URL")
else
  ACTUAL_ARGO_DOMAIN="${ARGO_DOMAIN}"
fi

# 保护自身订阅/隧道域名走直连，避免客户端代理更新订阅时死循环
SELF_DOMAIN_RULE=""
if [ -n "$ACTUAL_ARGO_DOMAIN" ]; then
  SELF_DOMAIN_RULE="  - DOMAIN,${ACTUAL_ARGO_DOMAIN},DIRECT"
fi

# 2. 修复并规范化 /sing-box/subscribe/proxies 节点格式
if [ -s "${SUB_DIR}/proxies" ]; then
  # (a) 移除 grpc-reality 中的非法空值 "flow: ,"，防止移动端严格 YAML 解析器报错
  sed -E -i 's/flow:[[:space:]]*,[[:space:]]*//g' "${SUB_DIR}/proxies"

  # (b) 将 smux 整数参数去掉引号，兼容 Stash / Clash Mi 等严格类型检查
  sed -E -i "s/max-connections:[[:space:]]*'([0-9]+)'/max-connections: \1/g; s/min-streams:[[:space:]]*'([0-9]+)'/min-streams: \1/g" "${SUB_DIR}/proxies"

  # (c) 同步主脚本 v1.3.31 修复：将 Argo 隧道下的 vmess-ws 从 80 无 TLS 升级为 443 + TLS
  if [ -n "$ACTUAL_ARGO_DOMAIN" ] && grep -q 'vmess-ws.*port: 80,.*tls: false' "${SUB_DIR}/proxies"; then
    sed -E -i "/vmess-ws/ s#port: 80, (uuid: [^,]+, udp: true,) tls: false,#port: 443, \1 tls: true, servername: ${ACTUAL_ARGO_DOMAIN},#" "${SUB_DIR}/proxies"
  fi
fi

# 3. 修复并增强 Shadowrocket (苹果小火箭) 订阅 (/sing-box/subscribe/shadowrocket)
if [ -s "${SUB_DIR}/shadowrocket" ]; then
  SR_DECODED=$(base64 -d "${SUB_DIR}/shadowrocket" 2>/dev/null || true)
  if [ -n "$SR_DECODED" ]; then
    SR_FIXED=""
    while IFS= read -r line; do
      [ -z "$line" ] && continue
      # 修复 IPv6 场景下 tuic:// 多套一层中括号的问题
      if [[ "$line" == tuic://* ]]; then
        line=$(sed 's/@\[\[/\@\[/g; s/\]\]:/\]:/g' <<< "$line")
      fi
      # 升级 vmess-ws 为 443 + TLS + SNI (兼容开启强制 HTTPS 的 Cloudflare 隧道)
      if [[ "$line" == vmess://* && "$line" == *vmess-ws* && "$line" != *"tls=1"* && -n "$ACTUAL_ARGO_DOMAIN" ]]; then
        b64_part=$(sed -E 's#^vmess://([^?]+)\?.*#\1#' <<< "$line")
        query_part=$(sed -E 's#^vmess://[^?]+\?(.*)#\1#' <<< "$line")
        decoded_b64=$(printf '%s' "$b64_part" | base64 -d 2>/dev/null || true)
        if [[ "$decoded_b64" == *:80 ]]; then
          new_b64=$(printf '%s' "${decoded_b64%:80}:443" | base64 -w0)
          line="vmess://${new_b64}?${query_part}&tls=1&sni=${ACTUAL_ARGO_DOMAIN}&allowInsecure=0"
        fi
      fi
      SR_FIXED+="${line}"$'\n'
    done <<< "$SR_DECODED"

    DISPLAY_NAME="${NODE_NAME:-sing-box}"
    SR_FINAL="STATUS=🚀 ${DISPLAY_NAME} 节点订阅"$'\n'"${SR_FIXED}"
    printf '%s' "$SR_FINAL" | sed '/^$/d' | base64 -w0 > "${SUB_DIR}/shadowrocket"
  fi
fi

# 4. 生成全平台通用内联版 Clash 配置 (/sing-box/subscribe/clash)
#    特点：内联全部节点 + 内联精简分流规则，零外部 rule-providers / geosite.dat 下载，
#          完美避开国内网络无法访问 cdn.jsdelivr.net 与苹果 iOS VPN 扩展 50MB 内存强杀限制！
if [ -s "${SUB_DIR}/proxies" ]; then
  cp -f "${SUB_DIR}/clash" "${SUB_DIR}/clash-origin" 2>/dev/null || true

  # 提取全部节点名称，构造 YAML 数组元素
  ALL_NODE_LINES=""
  AI_NODE_LINES=""
  while IFS= read -r nline; do
    # 仅匹配行首节点定义中的 {name: "..."，避免误匹配后面的 servername / grpc-service-name
    nname=$(sed -n 's/^[[:space:]]*-[[:space:]]*{[[:space:]]*name:[[:space:]]*"\([^"]*\)".*/\1/p' <<< "$nline")
    [ -z "$nname" ] && continue
    ALL_NODE_LINES+="      - \"${nname}\""$'\n'
    # 过滤香港节点供 AI 组使用
    if ! grep -Eiq '🇭🇰|港|hk|hongkong|hong kong' <<< "$nname"; then
      AI_NODE_LINES+="      - \"${nname}\""$'\n'
    fi
  done < "${SUB_DIR}/proxies"

  # 兜底：若所有节点均为香港节点，AI 组依然保留全部节点防止空数组报错
  [ -z "$AI_NODE_LINES" ] && AI_NODE_LINES="$ALL_NODE_LINES"

  PROXIES_BODY=$(sed '1d' "${SUB_DIR}/proxies")

  cat > "${SUB_DIR}/clash" << EOF
mixed-port: 7890
allow-lan: true
bind-address: '*'
mode: rule
log-level: info
ipv6: true
find-process-mode: off
unified-delay: true
tcp-concurrent: true
external-controller: 127.0.0.1:9090

experimental:
  ignore-resolve-fail: true

sniffer:
  enable: true
  override-destination: true
  parse-pure-ip: true
  sniff:
    HTTP:
      ports: [80, 8080-8880]
      override-destination: true
    TLS:
      ports: [443, 8443]
      override-destination: true
    QUIC:
      ports: [443, 8443]
      override-destination: true

dns:
  enable: true
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter-mode: blacklist
  prefer-h3: false
  respect-rules: true
  use-hosts: true
  use-system-hosts: false
  fake-ip-filter:
    - '+.lan'
    - '+.local'
    - '+.localdomain'
    - '+.arpa'
    - 'localhost.ptlogin2.qq.com'
    - 'time.*.com'
    - 'time.*.apple.com'
    - 'ntp.*.com'
    - '+.pool.ntp.org'
    - '+.stun.*.*'
    - '+.stun.*.*.*'
    - 'stun.l.google.com'
    - 'lens.l.google.com'
    - '+.msftconnecttest.com'
    - '+.msftncsi.com'
    - 'captive.apple.com'
    - '+.market.xiaomi.com'
    - '+.miwifi.com'
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  nameserver:
    - https://dns.alidns.com/dns-query
    - https://doh.pub/dns-query
  direct-nameserver:
    - https://dns.alidns.com/dns-query
  proxy-server-nameserver:
    - https://dns.alidns.com/dns-query
    - https://doh.pub/dns-query

proxies:
${PROXIES_BODY}

proxy-groups:
  - name: 🚀 节点选择
    type: select
    proxies:
      - ♻️ 自动选择
      - DIRECT
${ALL_NODE_LINES%$'\n'}

  - name: ♻️ 自动选择
    type: url-test
    url: https://www.gstatic.com/generate_204
    interval: 300
    tolerance: 50
    proxies:
${ALL_NODE_LINES%$'\n'}

  - name: ▶️ YouTube
    type: select
    proxies:
      - 🚀 节点选择
      - ♻️ 自动选择
${ALL_NODE_LINES%$'\n'}

  - name: 🤖 ChatGPT
    type: select
    proxies:
      - 🚀 节点选择
      - ♻️ 自动选择
${AI_NODE_LINES%$'\n'}

  - name: 📲 电报信息
    type: select
    proxies:
      - 🚀 节点选择
      - ♻️ 自动选择
${ALL_NODE_LINES%$'\n'}

  - name: 🍎 苹果服务
    type: select
    proxies:
      - DIRECT
      - 🚀 节点选择
      - ♻️ 自动选择

  - name: 🛑 全球拦截
    type: select
    proxies:
      - REJECT
      - DIRECT

  - name: 🐟 漏网之鱼
    type: select
    proxies:
      - 🚀 节点选择
      - ♻️ 自动选择
      - DIRECT

EOF

  if [ -s "${CUSTOM_DIR}/clash_rules.yaml" ]; then
    if [ -n "$SELF_DOMAIN_RULE" ]; then
      awk -v self_rule="$SELF_DOMAIN_RULE" '
        /^rules:/ { print; print self_rule; next }
        { print }
      ' "${CUSTOM_DIR}/clash_rules.yaml" >> "${SUB_DIR}/clash"
    else
      cat "${CUSTOM_DIR}/clash_rules.yaml" >> "${SUB_DIR}/clash"
    fi
  else
    cat >> "${SUB_DIR}/clash" << EOF
rules:
${SELF_DOMAIN_RULE}
  - GEOIP,LAN,DIRECT,no-resolve
  - GEOIP,CN,DIRECT
  - MATCH,🐟 漏网之鱼
EOF
  fi

  # 5. 额外生成一份 MRS 二进制规则集进阶版 (/sing-box/subscribe/clash-mrs)
  #    使用国内直连更稳的 testingcf.jsdelivr.net + 轻量 .mrs 二进制格式，供电脑端或进阶需求选用
  cat > "${SUB_DIR}/clash-mrs" << EOF
mixed-port: 7890
allow-lan: true
bind-address: '*'
mode: rule
log-level: info
ipv6: true
find-process-mode: off
unified-delay: true
tcp-concurrent: true
external-controller: 127.0.0.1:9090

experimental:
  ignore-resolve-fail: true

sniffer:
  enable: true
  override-destination: true
  parse-pure-ip: true
  sniff:
    HTTP:
      ports: [80, 8080-8880]
      override-destination: true
    TLS:
      ports: [443, 8443]
      override-destination: true
    QUIC:
      ports: [443, 8443]
      override-destination: true

dns:
  enable: true
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter-mode: blacklist
  prefer-h3: false
  respect-rules: true
  use-hosts: true
  use-system-hosts: false
  fake-ip-filter:
    - '+.lan'
    - '+.local'
    - '+.localdomain'
    - '+.arpa'
    - 'localhost.ptlogin2.qq.com'
    - 'time.*.com'
    - 'time.*.apple.com'
    - 'ntp.*.com'
    - '+.pool.ntp.org'
    - '+.stun.*.*'
    - '+.stun.*.*.*'
    - 'stun.l.google.com'
    - 'lens.l.google.com'
    - '+.msftconnecttest.com'
    - '+.msftncsi.com'
    - 'captive.apple.com'
    - '+.market.xiaomi.com'
    - '+.miwifi.com'
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  nameserver:
    - https://1.1.1.1/dns-query
    - https://8.8.8.8/dns-query
  nameserver-policy:
    "rule-set:ads": rcode://success
    "rule-set:cn,rule-set:private":
      - https://dns.alidns.com/dns-query
      - https://doh.pub/dns-query
  direct-nameserver:
    - https://dns.alidns.com/dns-query
  proxy-server-nameserver:
    - https://dns.alidns.com/dns-query
    - https://doh.pub/dns-query

proxies:
${PROXIES_BODY}

proxy-groups:
  - name: 🚀 节点选择
    type: select
    proxies:
      - ♻️ 自动选择
      - DIRECT
${ALL_NODE_LINES%$'\n'}

  - name: ♻️ 自动选择
    type: url-test
    url: https://www.gstatic.com/generate_204
    interval: 300
    tolerance: 50
    proxies:
${ALL_NODE_LINES%$'\n'}

  - name: ▶️ YouTube
    type: select
    proxies:
      - 🚀 节点选择
      - ♻️ 自动选择
${ALL_NODE_LINES%$'\n'}

  - name: 🤖 ChatGPT
    type: select
    proxies:
      - 🚀 节点选择
      - ♻️ 自动选择
${AI_NODE_LINES%$'\n'}

  - name: 📲 电报信息
    type: select
    proxies:
      - 🚀 节点选择
      - ♻️ 自动选择
${ALL_NODE_LINES%$'\n'}

  - name: 🍎 苹果服务
    type: select
    proxies:
      - DIRECT
      - 🚀 节点选择
      - ♻️ 自动选择

  - name: 🛑 全球拦截
    type: select
    proxies:
      - REJECT
      - DIRECT

  - name: 🐟 漏网之鱼
    type: select
    proxies:
      - 🚀 节点选择
      - ♻️ 自动选择
      - DIRECT

rules:
${SELF_DOMAIN_RULE}
  - DOMAIN-SUFFIX,jsdelivr.net,DIRECT
  - DOMAIN,clash.razord.top,DIRECT
  - DOMAIN,yacd.haishan.me,DIRECT
  - DOMAIN,board.zash.run.place,DIRECT
  - RULE-SET,private,DIRECT
  - RULE-SET,ads,🛑 全球拦截
  - RULE-SET,youtube,▶️ YouTube
  - DOMAIN-SUFFIX,gemini.google.com,🤖 ChatGPT
  - DOMAIN-SUFFIX,bard.google.com,🤖 ChatGPT
  - DOMAIN-SUFFIX,claude.ai,🤖 ChatGPT
  - DOMAIN-SUFFIX,anthropic.com,🤖 ChatGPT
  - RULE-SET,openai,🤖 ChatGPT
  - RULE-SET,icloud,🍎 苹果服务
  - RULE-SET,apple,🍎 苹果服务
  - RULE-SET,google,🚀 节点选择
  - RULE-SET,proxy,🚀 节点选择
  - RULE-SET,cn,DIRECT
  - RULE-SET,private_ip,DIRECT,no-resolve
  - RULE-SET,telegram_ip,📲 电报信息,no-resolve
  - RULE-SET,cn_ip,DIRECT,no-resolve
  - MATCH,🐟 漏网之鱼

rule-providers:
  private:
    type: http
    interval: 86400
    behavior: domain
    format: mrs
    url: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geosite/private.mrs"
    path: ./ruleset/private.mrs
  ads:
    type: http
    interval: 86400
    behavior: domain
    format: mrs
    url: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geosite/category-ads-all.mrs"
    path: ./ruleset/ads.mrs
  youtube:
    type: http
    interval: 86400
    behavior: domain
    format: mrs
    url: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geosite/youtube.mrs"
    path: ./ruleset/youtube.mrs
  openai:
    type: http
    interval: 86400
    behavior: domain
    format: mrs
    url: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geosite/openai.mrs"
    path: ./ruleset/openai.mrs
  icloud:
    type: http
    interval: 86400
    behavior: domain
    format: mrs
    url: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geosite/icloud.mrs"
    path: ./ruleset/icloud.mrs
  apple:
    type: http
    interval: 86400
    behavior: domain
    format: mrs
    url: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geosite/apple.mrs"
    path: ./ruleset/apple.mrs
  google:
    type: http
    interval: 86400
    behavior: domain
    format: mrs
    url: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geosite/google.mrs"
    path: ./ruleset/google.mrs
  proxy:
    type: http
    interval: 86400
    behavior: domain
    format: mrs
    url: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geosite/geolocation-!cn.mrs"
    path: ./ruleset/proxy.mrs
  cn:
    type: http
    interval: 86400
    behavior: domain
    format: mrs
    url: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geosite/cn.mrs"
    path: ./ruleset/cn.mrs
  private_ip:
    type: http
    interval: 86400
    behavior: ipcidr
    format: mrs
    url: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geoip/private.mrs"
    path: ./ruleset/private_ip.mrs
  telegram_ip:
    type: http
    interval: 86400
    behavior: ipcidr
    format: mrs
    url: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geoip/telegram.mrs"
    path: ./ruleset/telegram_ip.mrs
  cn_ip:
    type: http
    interval: 86400
    behavior: ipcidr
    format: mrs
    url: "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geoip/cn.mrs"
    path: ./ruleset/cn_ip.mrs
EOF
fi

# 6. 增强 Nginx 客户端 User-Agent 自适应识别 (覆盖 Clash Mi / Mihomo / FlClash / Stash / v2rayNG / 小火箭)
if [ -s "$NGINX_CONF_FILE" ]; then
  sed -E -i 's#~[*]v2rayN[[:space:]]+/v2rayn;#~*v2ray|hiddify|streisand  /v2rayn;#g' "$NGINX_CONF_FILE"
  sed -E -i 's#~[*]clash[[:space:]]+/clash;#~*clash|mihomo|stash|surfboard|karing  /clash;#g' "$NGINX_CONF_FILE"
  sed -E -i 's#~[*]SFM\|SFI\|SFA[[:space:]]+/sing-box;#~*SFM|SFI|SFA|sing-box     /sing-box;#g' "$NGINX_CONF_FILE"
  if ! grep -q 'profile-update-interval' "$NGINX_CONF_FILE"; then
    sed -E -i "s#(default_type 'text/plain; charset=utf-8';)#\1\n        add_header profile-update-interval 24;#" "$NGINX_CONF_FILE"
  fi
fi

# 7. 更新 /sing-box/list 与 /sing-box/subscribe/qr，让 `docker exec -it sing-box cat list` 清晰展示手机/电脑直连订阅
if [ -n "$BASE_SUB_URL" ] && [ -s "${WORK_DIR}/list" ]; then
  GREEN=$'\033[32m\033[01m'
  YELLOW=$'\033[33m\033[01m'
  CYAN=$'\033[36m\033[01m'
  RESET=$'\033[0m'

  MOBILE_SUMMARY="
*******************************************
${CYAN}📱 手机 & 电脑 一键订阅指南（复制对应链接直接导入）${RESET}

${GREEN}[1] 万能自适应订阅（推荐：苹果/安卓 Clash、小火箭、Sing-box、v2rayNG 自动识别）:${RESET}
${BASE_SUB_URL}/auto

${YELLOW}[2] 苹果/安卓/电脑 Clash 通用订阅（Clash Mi / FlClash / Clash Verge 免外链秒开版）:${RESET}
${BASE_SUB_URL}/clash

${YELLOW}[3] 苹果 Shadowrocket（小火箭）专用订阅:${RESET}
${BASE_SUB_URL}/shadowrocket

${YELLOW}[4] 安卓 v2rayNG / 电脑 V2rayN 订阅:${RESET}
${BASE_SUB_URL}/v2rayn

${YELLOW}[5] Sing-box 官方客户端（苹果 SFI / 安卓 SFA / Mac SFM）订阅:${RESET}
${BASE_SUB_URL}/sing-box

${YELLOW}[6] Clash 进阶规则集订阅（MRS 压缩规则版，适合电脑端深度分流）:${RESET}
${BASE_SUB_URL}/clash-mrs
*******************************************
"
  printf '%s\n' "$MOBILE_SUMMARY" >> "${WORK_DIR}/list"
  echo "$MOBILE_SUMMARY"
fi

echo "[custom] 移动端与全平台订阅优化完成！"
