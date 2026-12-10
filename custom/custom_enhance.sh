#!/usr/bin/env bash
# 核心增强脚本：协议回落伪装、BT 阻断、Nginx 加固、移动端专属订阅及防火墙端口放行清单生成
set -e

WORK_DIR="${WORK_DIR:-/sing-box}"
SUB_DIR="${WORK_DIR}/subscribe"
CONF_DIR="${WORK_DIR}/conf"
WWW_DIR="${WORK_DIR}/www"
CUSTOM_DIR="${CUSTOM_DIR:-${WORK_DIR}/custom}"
NGINX_CONF_FILE="${NGINX_CONF_FILE:-/etc/nginx/nginx.conf}"
JQ_BIN="${JQ_BIN:-${WORK_DIR}/jq}"
if [ ! -x "${JQ_BIN}" ] && command -v jq >/dev/null 2>&1; then
  JQ_BIN=$(command -v jq)
fi

PORT_NGINX="${PORT_NGINX:-${START_PORT:-8800}}"

echo "[custom] 正在应用抗主动探测加固、生成手机端专属订阅及防火墙端口清单..."

# 工具函数：安全修改可能带有顶部 // 注释的 sing-box JSONC 配置文件
apply_jq_conf() {
  local file="$1"
  shift
  [ -s "${file}" ] || return 0
  local comments body tmp_out
  comments=$(grep '^[[:space:]]*//' "${file}" || true)
  body=$(sed '/^[[:space:]]*\/\//d' "${file}")
  tmp_out=$(mktemp)
  if [ -n "${comments}" ]; then
    printf '%s\n' "${comments}" > "${tmp_out}"
  fi
  "${JQ_BIN}" "$@" <<< "${body}" | tr -d '\r' >> "${tmp_out}"
  mv -f "${tmp_out}" "${file}"
}

# 1. 准备本地伪装静态站点（供 Hysteria2 HTTP/3 masquerade 与 Trojan/Nginx 回落响应主动探测）
mkdir -p "${WWW_DIR}"
cat > "${WWW_DIR}/index.html" << 'EOF'
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Edge Gateway Service</title>
  <style>
    body { font-family: Georgia, serif; margin: 4rem auto; max-width: 640px; padding: 0 1.5rem; color: #1f2328; line-height: 1.6; }
    h1 { font-size: 1.5rem; border-bottom: 1px solid #d0d7de; padding-bottom: 0.5rem; }
    p { color: #57606a; font-size: 0.95rem; }
  </style>
</head>
<body>
  <h1>Service Node Online</h1>
  <p>The edge transport endpoint is operating normally. Direct directory listing is disabled.</p>
</body>
</html>
EOF

# 2. 结构化加固 sing-box 服务端配置
if [ -x "${JQ_BIN}" ]; then
  # (a) 同步服务端 Reality short_id 为非空派生值
  if [ -n "${REALITY_SHORT_ID}" ]; then
    for rfile in \
      "${CONF_DIR}/11_xtls-reality_inbounds.json" \
      "${CONF_DIR}/19_h2-reality_inbounds.json" \
      "${CONF_DIR}/20_grpc-reality_inbounds.json"; do
      apply_jq_conf "${rfile}" --arg sid "${REALITY_SHORT_ID}" '.inbounds[0].tls.reality.short_id = [$sid]'
    done
  fi

  # (b) Hysteria2 注入本地 HTTP/3 网页回落伪装（探测器无密码访问时返回正常网页）
  apply_jq_conf "${CONF_DIR}/12_hysteria2_inbounds.json" \
    --arg www "${WWW_DIR}" \
    '.inbounds[0].masquerade = {"type": "file", "directory": $www}'

  # (c) Trojan 注入本地 Nginx 回落（消除未授权探测立即断连特征）
  apply_jq_conf "${CONF_DIR}/16_trojan_inbounds.json" \
    --argjson port "${PORT_NGINX}" \
    '.inbounds[0].fallback = {"server": "127.0.0.1", "server_port": $port}'

  # (d) 服务端路由阻断 BitTorrent 协议（防客户端后台 P2P 产生海量特征连接或引发机房投诉）
  if [ -s "${CONF_DIR}/03_route.json" ]; then
    apply_jq_conf "${CONF_DIR}/03_route.json" '
      if any(.route.rules[]?; (.protocol // []) | index("bittorrent")) then .
      else
        .route.rules = (
          [.route.rules[0]] +
          [{"protocol": ["bittorrent"], "action": "reject"}] +
          (.route.rules[1:] // [])
        )
      end
    '
  fi
fi

# 校验加固后的 sing-box 配置合法性
if [ -x "${WORK_DIR}/sing-box" ] && [ -d "${CONF_DIR}" ]; then
  "${WORK_DIR}/sing-box" check -C "${CONF_DIR}"
fi

# 3. 提取当前实际的订阅根地址与 UUID（兼容固定 Argo 域名和临时 TryCloudflare 隧道）
BASE_SUB_URL=""
if [ -s "${SUB_DIR}/qr" ]; then
  BASE_SUB_URL=$(grep -Eo 'https?://[^[:space:]"'"'"']+/auto' "${SUB_DIR}/qr" | head -n1 | sed 's#/auto$##')
fi
ACTUAL_ARGO_DOMAIN=""
ACTUAL_UUID=""
if [ -n "${BASE_SUB_URL}" ]; then
  ACTUAL_ARGO_DOMAIN=$(sed -E 's#^https?://([^/]+)/.*#\1#' <<< "${BASE_SUB_URL}")
  ACTUAL_UUID=$(sed -E 's#^https?://[^/]+/([^/]+)$#\1#' <<< "${BASE_SUB_URL}")
else
  ACTUAL_ARGO_DOMAIN="${ARGO_DOMAIN}"
  ACTUAL_UUID="${UUID}"
fi

SELF_DOMAIN_RULE=""
if [ -n "${ACTUAL_ARGO_DOMAIN}" ]; then
  SELF_DOMAIN_RULE="  - DOMAIN,${ACTUAL_ARGO_DOMAIN},DIRECT"
fi

# 4. 修复原版 proxies/clash 兼容性与自引用死锁，并生成手机端专属订阅
if [ -s "${SUB_DIR}/proxies" ]; then
  # 4a. 修复原版 proxies 中严格 YAML 解析器兼容性（空 flow、字符串整型）与 Argo 443 TLS
  sed -E -i 's/flow:[[:space:]]*,[[:space:]]*//g' "${SUB_DIR}/proxies"
  sed -E -i "s/max-connections:[[:space:]]*'([0-9]+)'/max-connections: \1/g; s/min-streams:[[:space:]]*'([0-9]+)'/min-streams: \1/g" "${SUB_DIR}/proxies"
  if [ -n "${ACTUAL_ARGO_DOMAIN}" ] && grep -q 'vmess-ws.*port: 80,.*tls: false' "${SUB_DIR}/proxies"; then
    sed -E -i "/vmess-ws/ s#port: 80, (uuid: [^,]+, udp: true,) tls: false,#port: 443, \1 tls: true, servername: ${ACTUAL_ARGO_DOMAIN},#" "${SUB_DIR}/proxies"
  fi

  # 4b. 加固原版 /clash（保留上游策略组与规则集，破除 proxy-providers 自引用 EOF 死锁与重建旧缓存卡死）
  if [ -s "${SUB_DIR}/clash" ]; then
    PROXIES_VER=$(sha256sum "${SUB_DIR}/proxies" | awk '{print substr($1, 1, 8)}')
    HAS_SELF_RULE=0
    HAS_SELF_DNS=0
    HAS_PP_DIRECT=0
    HAS_PSN_ALIDNS=0
    if [ -n "${ACTUAL_ARGO_DOMAIN}" ]; then
      grep -Fq "DOMAIN,${ACTUAL_ARGO_DOMAIN},DIRECT" "${SUB_DIR}/clash" && HAS_SELF_RULE=1 || true
      grep -Fq "\"${ACTUAL_ARGO_DOMAIN}\":" "${SUB_DIR}/clash" && HAS_SELF_DNS=1 || true
    fi
    awk '
      /^proxy-providers:/ { in_pp = 1; next }
      /^[^[:space:]#]/ { in_pp = 0 }
      in_pp && /^[[:space:]]*proxy:[[:space:]]*DIRECT[[:space:]]*$/ { found = 1 }
      END { exit (found ? 0 : 1) }
    ' "${SUB_DIR}/clash" && HAS_PP_DIRECT=1 || true
    awk '
      /^[[:space:]]*proxy-server-nameserver:[[:space:]]*$/ { in_psn = 1; next }
      in_psn && !/^[[:space:]]*-/ { in_psn = 0 }
      in_psn && index($0, "dns.alidns.com") > 0 { found = 1 }
      END { exit (found ? 0 : 1) }
    ' "${SUB_DIR}/clash" && HAS_PSN_ALIDNS=1 || true

    awk \
      -v ver="${PROXIES_VER}" \
      -v domain="${ACTUAL_ARGO_DOMAIN}" \
      -v has_self_rule="${HAS_SELF_RULE}" \
      -v has_self_dns="${HAS_SELF_DNS}" \
      -v has_pp_direct="${HAS_PP_DIRECT}" \
      -v has_psn_alidns="${HAS_PSN_ALIDNS}" '
      BEGIN { in_pp = 0 }
      {
        sub(/\r$/, "")
        line = $0

        if (line ~ /^proxy-providers:/) {
          in_pp = 1
        } else if (line ~ /^[^[:space:]#]/) {
          in_pp = 0
        }

        # proxy-providers 强制直连拉取并附带内容版本摘要（配置变化时自动失效旧缓存，避免死锁报 EOF）
        if (in_pp && line ~ /^[[:space:]]*url:[[:space:]]*["'\'']?https?:\/\/[^[:space:]"'\''?]+\/proxies(\?v=[0-9a-f]+)?["'\'']?[[:space:]]*$/) {
          sub(/\?v=[0-9a-f]+/, "", line)
          sub(/\/proxies/, "/proxies?v=" ver, line)
          print line
          if (!has_pp_direct) {
            match(line, /^[[:space:]]*/)
            print substr(line, 1, RLENGTH) "proxy: DIRECT"
            has_pp_direct = 1
          }
          next
        }

        # rules 顶部注入自身订阅域名直连，避免刷新订阅走自身代理回环
        if (domain != "" && !has_self_rule && line ~ /^rules:[[:space:]]*$/) {
          print line
          print "  - DOMAIN," domain ",DIRECT"
          has_self_rule = 1
          next
        }

        # nameserver-policy 补充自身订阅域名走国内 DoH，避免代理不可用时解析死锁
        if (domain != "" && !has_self_dns && line ~ /^[[:space:]]*nameserver-policy:[[:space:]]*$/) {
          match(line, /^[[:space:]]*/)
          indent = substr(line, 1, RLENGTH)
          print line
          print indent "  \"" domain "\":"
          print indent "    - https://dns.alidns.com/dns-query"
          print indent "    - https://doh.pub/dns-query"
          has_self_dns = 1
          next
        }

        # proxy-server-nameserver 补充阿里 DoH 冗余，避免单一 doh.pub 抖动导致节点域名解析失败
        if (!has_psn_alidns && line ~ /^[[:space:]]*proxy-server-nameserver:[[:space:]]*$/) {
          match(line, /^[[:space:]]*/)
          print line
          print substr(line, 1, RLENGTH) "  - https://dns.alidns.com/dns-query"
          has_psn_alidns = 1
          next
        }

        print line
      }
    ' "${SUB_DIR}/clash" > "${SUB_DIR}/clash.tmp" && mv -f "${SUB_DIR}/clash.tmp" "${SUB_DIR}/clash"
  fi

  # 4c. 基于已修复的 proxies 构建手机端单文件订阅（区分直连高速节点与 Argo CDN 保底节点）
  ALL_NODE_LINES=""
  DIRECT_NODE_LINES=""
  WS_NODE_LINES=""
  AI_NODE_LINES=""
  while IFS= read -r nline; do
    nname=$(sed -n 's/^[[:space:]]*-[[:space:]]*{[[:space:]]*name:[[:space:]]*"\([^"]*\)".*/\1/p' <<< "${nline}")
    [ -z "${nname}" ] && continue
    entry="      - \"${nname}\""$'\n'
    ALL_NODE_LINES+="${entry}"
    if [[ "${nname}" == *"vless-ws-tls"* || "${nname}" == *"vmess-ws"* ]]; then
      WS_NODE_LINES+="${entry}"
    else
      DIRECT_NODE_LINES+="${entry}"
    fi
    if ! grep -Eiq '🇭🇰|港|hk|hongkong|hong kong' <<< "${nname}"; then
      AI_NODE_LINES+="${entry}"
    fi
  done < "${SUB_DIR}/proxies"

  [ -z "${AI_NODE_LINES}" ] && AI_NODE_LINES="${ALL_NODE_LINES}"
  FAST_POOL_LINES="${DIRECT_NODE_LINES:-${ALL_NODE_LINES}}"
  FALLBACK_POOL_LINES="${DIRECT_NODE_LINES}${WS_NODE_LINES}"
  [ -z "${FALLBACK_POOL_LINES}" ] && FALLBACK_POOL_LINES="${ALL_NODE_LINES}"

  PROXIES_BODY=$(sed '1d' "${SUB_DIR}/proxies")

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
      - 🛡️ 自动容灾
      - ♻️ 自动选择
      - DIRECT
${ALL_NODE_LINES%$'\n'}

  - name: 🛡️ 自动容灾
    type: fallback
    url: https://www.gstatic.com/generate_204
    interval: 600
    lazy: true
    proxies:
${FALLBACK_POOL_LINES%$'\n'}

  - name: ♻️ 自动选择
    type: url-test
    url: https://www.gstatic.com/generate_204
    interval: 600
    tolerance: 50
    lazy: true
    proxies:
${FAST_POOL_LINES%$'\n'}

  - name: ▶️ YouTube
    type: select
    proxies:
      - 🚀 节点选择
      - 🛡️ 自动容灾
      - ♻️ 自动选择
${ALL_NODE_LINES%$'\n'}

  - name: 🤖 ChatGPT
    type: select
    proxies:
      - 🚀 节点选择
      - 🛡️ 自动容灾
      - ♻️ 自动选择
${AI_NODE_LINES%$'\n'}

  - name: 📲 电报信息
    type: select
    proxies:
      - 🚀 节点选择
      - 🛡️ 自动容灾
      - ♻️ 自动选择
${ALL_NODE_LINES%$'\n'}

  - name: 🍎 苹果服务
    type: select
    proxies:
      - DIRECT
      - 🚀 节点选择
      - 🛡️ 自动容灾

  - name: 🛑 全球拦截
    type: select
    proxies:
      - REJECT
      - DIRECT

  - name: 🐟 漏网之鱼
    type: select
    proxies:
      - 🚀 节点选择
      - 🛡️ 自动容灾
      - DIRECT

EOF

  if [ -s "${CUSTOM_DIR}/clash_rules.yaml" ]; then
    if [ -n "${SELF_DOMAIN_RULE}" ]; then
      awk -v self_rule="${SELF_DOMAIN_RULE}" '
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

# 5. 新增手机版小火箭增强订阅 /shadowrocket-mobile（原版 /shadowrocket 保留不动）
if [ -s "${SUB_DIR}/shadowrocket" ]; then
  SR_DECODED=$(base64 -d "${SUB_DIR}/shadowrocket" 2>/dev/null || true)
  if [ -n "${SR_DECODED}" ]; then
    SR_FIXED=""
    while IFS= read -r line; do
      [ -z "${line}" ] && continue
      if [[ "${line}" == tuic://* ]]; then
        line=$(sed 's/@\[\[/\@\[/g; s/\]\]:/\]:/g' <<< "${line}")
      fi
      if [[ "${line}" == vmess://* && "${line}" == *vmess-ws* && "${line}" != *"tls=1"* && -n "${ACTUAL_ARGO_DOMAIN}" ]]; then
        b64_part=$(sed -E 's#^vmess://([^?]+)\?.*#\1#' <<< "${line}")
        query_part=$(sed -E 's#^vmess://[^?]+\?(.*)#\1#' <<< "${line}")
        decoded_b64=$(printf '%s' "${b64_part}" | base64 -d 2>/dev/null || true)
        if [[ "${decoded_b64}" == *:80 ]]; then
          new_b64=$(printf '%s' "${decoded_b64%:80}:443" | base64 -w0)
          line="vmess://${new_b64}?${query_part}&tls=1&sni=${ACTUAL_ARGO_DOMAIN}&allowInsecure=0"
        fi
      fi
      SR_FIXED+="${line}"$'\n'
    done <<< "${SR_DECODED}"
    DISPLAY_NAME="${NODE_NAME:-sing-box}"
    printf '%s' "STATUS=🚀 ${DISPLAY_NAME} 手机订阅"$'\n'"${SR_FIXED}" | sed '/^$/d' | base64 -w0 > "${SUB_DIR}/shadowrocket-mobile"
  else
    cp -f "${SUB_DIR}/shadowrocket" "${SUB_DIR}/shadowrocket-mobile"
  fi
fi

# 6. 加固 Nginx：关闭目录遍历 autoindex、挂载根路径伪装页，并新增 /mobile 手机自适应路由
if [ -s "${NGINX_CONF_FILE}" ]; then
  sed -i 's/autoindex[[:space:]]\+on;/autoindex off;/g' "${NGINX_CONF_FILE}"
  if [ -n "${ACTUAL_UUID}" ] && ! grep -q 'mobile_path' "${NGINX_CONF_FILE}"; then
    awk -v uuid="${ACTUAL_UUID}" -v sub_dir="${SUB_DIR}" -v www_dir="${WWW_DIR}" '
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
        print "      # 伪装静态首页（供主动探测回落响应）"
        print "      location = / {"
        print "        root " www_dir ";"
        print "        index index.html;"
        print "      }"
        print ""
        print "      # 新增手机端自适应订阅 (/mobile)"
        print "      location = /" uuid "/mobile {"
        print "        default_type '\''text/plain; charset=utf-8'\'';"
        print "        add_header profile-update-interval 24;"
        print "        alias " sub_dir "$mobile_path;"
        print "      }"
        print ""
      }
      { print }
    ' "${NGINX_CONF_FILE}" > "${NGINX_CONF_FILE}.tmp" && mv -f "${NGINX_CONF_FILE}.tmp" "${NGINX_CONF_FILE}"
  fi
fi

# 7. 从真实生效的 conf/*_inbounds.json 提取端口，生成《防火墙 / 云安全组放行清单》 (/sing-box/ports)
PORTS_FILE="${WORK_DIR}/ports"
UFW_CMDS=()
IPT_CMDS=()
TABLE_ROWS=""

if [ -x "${JQ_BIN}" ] && [ -d "${CONF_DIR}" ]; then
  shopt -s nullglob
  for cfile in "${CONF_DIR}"/[0-9][0-9]_*_inbounds.json; do
    body=$(sed '/^[[:space:]]*\/\//d' "${cfile}")
    while IFS='|' read -r tag itype listen lport; do
      [ -z "${lport}" ] || [ "${lport}" = "null" ] && continue
      proto_label="${tag#"${NODE_NAME:-sing-box}" }"
      [ -z "${proto_label}" ] && proto_label="${itype}"

      if [ "${listen}" = "127.0.0.1" ]; then
        TABLE_ROWS+=$(printf "%-18s %-11s %-11s %s\n" "${proto_label}" "(Argo隧道)" "内部回源" "🔒 无需开放任何公网端口")$'\n'
        continue
      fi

      case "${itype}" in
        hysteria2|tuic)
          trans_str="UDP"
          UFW_CMDS+=( "ufw allow ${lport}/udp" )
          IPT_CMDS+=( "iptables -I INPUT -p udp --dport ${lport} -j ACCEPT" )
          ;;
        shadowsocks|snell)
          trans_str="TCP+UDP"
          UFW_CMDS+=( "ufw allow ${lport}/tcp" "ufw allow ${lport}/udp" )
          IPT_CMDS+=( "iptables -I INPUT -p tcp --dport ${lport} -j ACCEPT" "iptables -I INPUT -p udp --dport ${lport} -j ACCEPT" )
          ;;
        *)
          trans_str="TCP"
          UFW_CMDS+=( "ufw allow ${lport}/tcp" )
          IPT_CMDS+=( "iptables -I INPUT -p tcp --dport ${lport} -j ACCEPT" )
          ;;
      esac
      TABLE_ROWS+=$(printf "%-18s %-11s %-11s %s\n" "${proto_label}" "${lport}" "${trans_str}" "✅ 必须放行 入站 ${trans_str} ${lport}")$'\n'
    done < <("${JQ_BIN}" -r '.inbounds[] | [(.tag // ""), (.type // ""), (.listen // "::"), ((.listen_port // "") | tostring)] | join("|")' <<< "${body}" | tr -d '\r')
  done
  shopt -u nullglob
fi

TABLE_ROWS+=$(printf "%-18s %-11s %-11s %s\n" "nginx (本地反代)" "${PORT_NGINX}" "127.0.0.1" "🚫 仅本地监听，严禁公网放行")$'\n'

UFW_JOINED=""
IPT_JOINED=""
if [ "${#UFW_CMDS[@]}" -gt 0 ]; then
  printf -v UFW_JOINED '%s && ' "${UFW_CMDS[@]}"
  UFW_JOINED="${UFW_JOINED% && }"
  printf -v IPT_JOINED '%s && ' "${IPT_CMDS[@]}"
  IPT_JOINED="${IPT_JOINED% && }"
else
  UFW_JOINED="# 当前仅启用 Argo 隧道协议，无需在防火墙/安全组开放任何入站业务端口！"
  IPT_JOINED="# 无需放行额外公网入站端口"
fi

cat > "${PORTS_FILE}" << EOF
==================== 防火墙 / 云安全组放行清单 ====================
已启用协议         公网端口    传输协议    云安全组 / 防火墙操作
-------------------------------------------------------------------
${TABLE_ROWS%$'\n'}
-------------------------------------------------------------------
伪装参数摘要:
  Reality 借用目标 (REALITY_SNI) : ${REALITY_SNI:-默认} (short_id: ${REALITY_SHORT_ID:-无}, 指纹: ${REALITY_FP:-chrome})
  TLS 证书域名     (TLS_SNI)     : ${TLS_SNI:-默认} (~10年免维护去模板化证书)

宿主机防火墙一键放行参考命令:
  UFW     : ${UFW_JOINED}
  iptables: ${IPT_JOINED}
  快捷查看: docker exec -it sing-box cat ports
===================================================================
EOF

# 8. 在 /sing-box/list 中插入手机专用订阅链接，并在末尾附上端口放行清单后统一输出
if [ -s "${WORK_DIR}/list" ]; then
  if [ -n "${BASE_SUB_URL}" ] && ! grep -q '/clash-mobile' "${WORK_DIR}/list"; then
    awk -v base="${BASE_SUB_URL}" '
      index($0, base "/clash") > 0 && substr($0, index($0, base "/clash") + length(base "/clash"), 1) !~ /[a-zA-Z0-9_-]/ {
        print
        print ""
        print "Clash 手机订阅 (苹果/安卓 Clash 专用):"
        print base "/clash-mobile"
        next
      }
      index($0, base "/shadowrocket") > 0 {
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
  fi

  if ! grep -q '防火墙 / 云安全组放行清单' "${WORK_DIR}/list"; then
    printf '\n' >> "${WORK_DIR}/list"
    cat "${PORTS_FILE}" >> "${WORK_DIR}/list"
  fi

  cat "${WORK_DIR}/list"
fi

echo "[custom] 全部防检测加固与订阅增强已完成！"
