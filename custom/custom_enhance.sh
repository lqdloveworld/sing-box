#!/usr/bin/env bash
set -e

WORK_DIR="${WORK_DIR:-/sing-box}"
SUB_DIR="${WORK_DIR}/subscribe"
CUSTOM_DIR="${CUSTOM_DIR:-${WORK_DIR}/custom}"
NGINX_CONF_FILE="${NGINX_CONF_FILE:-/etc/nginx/nginx.conf}"

echo "[custom] 正在保留原版全部订阅，并新增手机端专用订阅 (/clash-mobile 与 /mobile)..."

# 1. 提取当前实际的订阅根地址与 UUID (兼容固定 Argo 域名和临时 TryCloudflare 隧道)
BASE_SUB_URL=""
if [ -s "${SUB_DIR}/qr" ]; then
  BASE_SUB_URL=$(grep -Eo 'https?://[^[:space:]"'"'"']+/auto' "${SUB_DIR}/qr" | head -n1 | sed 's#/auto$##')
fi
ACTUAL_ARGO_DOMAIN=""
ACTUAL_UUID=""
if [ -n "$BASE_SUB_URL" ]; then
  ACTUAL_ARGO_DOMAIN=$(sed -E 's#^https?://([^/]+)/.*#\1#' <<< "$BASE_SUB_URL")
  ACTUAL_UUID=$(sed -E 's#^https?://[^/]+/([^/]+)$#\1#' <<< "$BASE_SUB_URL")
else
  ACTUAL_ARGO_DOMAIN="${ARGO_DOMAIN}"
  ACTUAL_UUID="${UUID}"
fi

SELF_DOMAIN_RULE=""
if [ -n "$ACTUAL_ARGO_DOMAIN" ]; then
  SELF_DOMAIN_RULE="  - DOMAIN,${ACTUAL_ARGO_DOMAIN},DIRECT"
fi

# 2. 基于原版 proxies 在内存中构建手机端干净节点列表（绝不改动原版 /clash、/proxies 等任何原有订阅文件）
if [ -s "${SUB_DIR}/proxies" ]; then
  MOBILE_PROXIES_FILE=$(mktemp)
  cp -f "${SUB_DIR}/proxies" "$MOBILE_PROXIES_FILE"

  # (a) 移除 grpc-reality 中的空值语法 "flow: ,"，防止移动端严格 YAML 解析器报错
  sed -E -i 's/flow:[[:space:]]*,[[:space:]]*//g' "$MOBILE_PROXIES_FILE"

  # (b) 将 smux 整数参数去掉引号，兼容 Stash / Clash Mi 等严格类型检查
  sed -E -i "s/max-connections:[[:space:]]*'([0-9]+)'/max-connections: \1/g; s/min-streams:[[:space:]]*'([0-9]+)'/min-streams: \1/g" "$MOBILE_PROXIES_FILE"

  # (c) 将手机端 Argo 隧道下的 vmess-ws 升级为 443 + TLS + SNI
  if [ -n "$ACTUAL_ARGO_DOMAIN" ] && grep -q 'vmess-ws.*port: 80,.*tls: false' "$MOBILE_PROXIES_FILE"; then
    sed -E -i "/vmess-ws/ s#port: 80, (uuid: [^,]+, udp: true,) tls: false,#port: 443, \1 tls: true, servername: ${ACTUAL_ARGO_DOMAIN},#" "$MOBILE_PROXIES_FILE"
  fi

  # 提取全部节点名称，构造策略组节点列表
  ALL_NODE_LINES=""
  AI_NODE_LINES=""
  while IFS= read -r nline; do
    nname=$(sed -n 's/^[[:space:]]*-[[:space:]]*{[[:space:]]*name:[[:space:]]*"\([^"]*\)".*/\1/p' <<< "$nline")
    [ -z "$nname" ] && continue
    ALL_NODE_LINES+="      - \"${nname}\""$'\n'
    if ! grep -Eiq '🇭🇰|港|hk|hongkong|hong kong' <<< "$nname"; then
      AI_NODE_LINES+="      - \"${nname}\""$'\n'
    fi
  done < "$MOBILE_PROXIES_FILE"

  [ -z "$AI_NODE_LINES" ] && AI_NODE_LINES="$ALL_NODE_LINES"
  PROXIES_BODY=$(sed '1d' "$MOBILE_PROXIES_FILE")
  rm -f "$MOBILE_PROXIES_FILE"

  # 3. 单独新增手机端专属 Clash 订阅文件: /sing-box/subscribe/clash-mobile
  #    原版 /sing-box/subscribe/clash 保持 100% 原样不变！
  cat > "${SUB_DIR}/clash-mobile" << EOF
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
      ' "${CUSTOM_DIR}/clash_rules.yaml" >> "${SUB_DIR}/clash-mobile"
    else
      cat "${CUSTOM_DIR}/clash_rules.yaml" >> "${SUB_DIR}/clash-mobile"
    fi
  else
    cat >> "${SUB_DIR}/clash-mobile" << EOF
rules:
${SELF_DOMAIN_RULE}
  - GEOIP,LAN,DIRECT,no-resolve
  - GEOIP,CN,DIRECT
  - MATCH,🐟 漏网之鱼
EOF
  fi
fi

# 4. 单独新增手机版小火箭增强文件 /sing-box/subscribe/shadowrocket-mobile（原版 /shadowrocket 同样保留不动）
if [ -s "${SUB_DIR}/shadowrocket" ]; then
  SR_DECODED=$(base64 -d "${SUB_DIR}/shadowrocket" 2>/dev/null || true)
  if [ -n "$SR_DECODED" ]; then
    SR_FIXED=""
    while IFS= read -r line; do
      [ -z "$line" ] && continue
      if [[ "$line" == tuic://* ]]; then
        line=$(sed 's/@\[\[/\@\[/g; s/\]\]:/\]:/g' <<< "$line")
      fi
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
    printf '%s' "STATUS=🚀 ${DISPLAY_NAME} 手机订阅"$'\n'"${SR_FIXED}" | sed '/^$/d' | base64 -w0 > "${SUB_DIR}/shadowrocket-mobile"
  else
    cp -f "${SUB_DIR}/shadowrocket" "${SUB_DIR}/shadowrocket-mobile"
  fi
fi

# 5. 在 Nginx 中保留原有的 /auto 等全部路由不动，单独新增 /mobile 手机自适应路由
if [ -s "$NGINX_CONF_FILE" ] && [ -n "$ACTUAL_UUID" ] && ! grep -q 'mobile_path' "$NGINX_CONF_FILE"; then
  awk -v uuid="$ACTUAL_UUID" -v sub_dir="$SUB_DIR" '
    /http[[:space:]]*\{/ {
      print
      print "    map $http_user_agent $mobile_path {"
      print "      default                                /clash-mobile;"
      print "      ~*ShadowRocket                         /shadowrocket-mobile;"
      print "      ~*v2ray|hiddify|streisand              /v2rayn;"
      print "      ~*Throne|Neko                          /throne;"
      print "      ~*SFM|SFI|SFA|sing-box                 /sing-box;"
      print "      ~*clash|mihomo|stash|surfboard|karing  /clash-mobile;"
      print "    }"
      next
    }
    /location ~ \^\/.*\/auto/ {
      print "      # 新增手机端自适应订阅 (/mobile)"
      print "      location = /" uuid "/mobile {"
      print "        default_type '\''text/plain; charset=utf-8'\'';"
      print "        add_header profile-update-interval 24;"
      print "        alias " sub_dir "$mobile_path;"
      print "      }"
      print ""
    }
    { print }
  ' "$NGINX_CONF_FILE" > "${NGINX_CONF_FILE}.tmp" && mv -f "${NGINX_CONF_FILE}.tmp" "$NGINX_CONF_FILE"
fi

# 6. 在 /sing-box/list 原有订阅列表下方，无缝插入新增的手机专用订阅链接（原有链接 100% 原样保留）
if [ -n "$BASE_SUB_URL" ] && [ -s "${WORK_DIR}/list" ]; then
  awk -v base="$BASE_SUB_URL" '
    index($0, base "/clash") > 0 && substr($0, index($0, base "/clash") + length(base "/clash"), 1) !~ /[a-zA-Z0-9_-]/ {
      print
      print ""
      print "Clash 手机订阅 (苹果/安卓 Clash 专用):"
      print base "/clash-mobile"
      next
    }
    index($0, base "/shadowrocket") > 0 {
      # 若原行末尾带有颜色复位符 \033[0m，把新增项插在颜色复位之前，保持一致的黄色高亮风格
      reset_pos = index($0, "\033[0m")
      if (reset_pos > 0) {
        prefix = substr($0, 1, reset_pos - 1)
        suffix = substr($0, reset_pos)
        print prefix
        print ""
        print "手机自适应订阅 (苹果/安卓 Clash、小火箭、v2rayNG 一链通用):"
        print base "/mobile" suffix
      } else {
        print
        print ""
        print "\033[33m\033[01m手机自适应订阅 (苹果/安卓 Clash、小火箭、v2rayNG 一链通用):"
        print base "/mobile\033[0m"
      }
      next
    }
    { print }
  ' "${WORK_DIR}/list" > "${WORK_DIR}/list.tmp" && mv -f "${WORK_DIR}/list.tmp" "${WORK_DIR}/list"

  echo "[custom] 新增手机订阅链接:"
  echo "  - Clash 手机订阅: ${BASE_SUB_URL}/clash-mobile"
  echo "  - 手机自适应订阅: ${BASE_SUB_URL}/mobile"
fi
