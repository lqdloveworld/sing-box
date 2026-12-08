#!/usr/bin/env bash
# 前置环境准备脚本：负责身份持久化、独立/离散端口分配、真实域名选择及去模板化证书准备
set -e

WORK_DIR="${WORK_DIR:-/sing-box}"
CERT_DIR="${WORK_DIR}/cert"
IDENTITY_FILE="${CERT_DIR}/.custom_identity.env"
mkdir -p "${CERT_DIR}"

is_valid_uuid() {
  [[ "$1" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]
}

# 1. 读取已持久化的节点身份（仅解析受信任的键值对，禁止直接 source 外部文本）
SAVED_UUID=""
if [ -s "${IDENTITY_FILE}" ]; then
  SAVED_UUID=$(sed -n 's/^SAVED_UUID=\([0-9a-fA-F-]\{36\}\)$/\1/p' "${IDENTITY_FILE}" | head -n1)
  if [ -n "${SAVED_UUID}" ] && ! is_valid_uuid "${SAVED_UUID}"; then
    SAVED_UUID=""
  fi
fi

if [ -n "${UUID}" ]; then
  UUID=$(sed 's/^[[:space:]]*//; s/[[:space:]]*$//' <<< "${UUID}")
fi
if [ -n "${UUID}" ] && ! is_valid_uuid "${UUID}"; then
  echo "[custom] 警告：UUID='${UUID}' 不是标准 UUID 格式，已自动回退为持久化或新生成的 UUID" >&2
  UUID=""
fi

if [ -z "${UUID}" ]; then
  if [ -n "${SAVED_UUID}" ]; then
    UUID="${SAVED_UUID}"
  elif [ -r /proc/sys/kernel/random/uuid ]; then
    UUID=$(cat /proc/sys/kernel/random/uuid)
  else
    raw_hex=$(openssl rand -hex 16)
    UUID="${raw_hex:0:8}-${raw_hex:8:4}-4${raw_hex:13:3}-a${raw_hex:17:3}-${raw_hex:20:12}"
  fi
fi
export UUID

# 更新持久化文件中的 UUID（保留其中可能已存在的 Reality 密钥）
if [ "${SAVED_UUID}" != "${UUID}" ]; then
  if [ -s "${IDENTITY_FILE}" ]; then
    grep -v '^SAVED_UUID=' "${IDENTITY_FILE}" > "${IDENTITY_FILE}.tmp" || true
    mv -f "${IDENTITY_FILE}.tmp" "${IDENTITY_FILE}"
  fi
  echo "SAVED_UUID=${UUID}" >> "${IDENTITY_FILE}"
fi

# 辅助函数：基于 UUID 与标签做确定性 SHA-256 派生
derive_hex() {
  printf '%s:%s' "${UUID}" "$1" | sha256sum | awk '{print $1}'
}

hex_to_uint() {
  local h="${1:0:8}"
  echo $(( 16#${h} ))
}

is_valid_domain() {
  [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$ ]]
}

# 2. 真实高信誉 TLS 1.3 + H2 白名单域名池（公网 DNS 100% 真实存在，避免假域名 NXDOMAIN 特征）
REAL_SNI_POOL=(
  "www.microsoft.com"
  "learn.microsoft.com"
  "www.apple.com"
  "developer.apple.com"
  "dl.google.com"
  "aws.amazon.com"
  "s0.awsstatic.com"
  "d1.awsstatic.com"
  "www.bing.com"
  "www.ibm.com"
  "www.thunderbird.net"
  "www.nvidia.com"
  "www.amd.com"
  "www.intel.com"
  "www.oracle.com"
  "www.cisco.com"
)
POOL_SIZE=${#REAL_SNI_POOL[@]}

if [ -n "${REALITY_SNI}" ] && ! is_valid_domain "${REALITY_SNI}"; then
  echo "[custom] 警告：REALITY_SNI='${REALITY_SNI}' 格式不合法，回退为自动白名单域名" >&2
  REALITY_SNI=""
fi
if [ -z "${REALITY_SNI}" ]; then
  r_idx=$(( $(hex_to_uint "$(derive_hex reality_sni)") % POOL_SIZE ))
  REALITY_SNI="${REAL_SNI_POOL[$r_idx]}"
fi
export REALITY_SNI

# 若用户挂载了自有证书，且未显式指定 TLS_SNI，优先从自有证书提取域名
CUSTOM_CERT_FILE="${CUSTOM_CERT_FILE:-${CERT_DIR}/custom.crt}"
CUSTOM_KEY_FILE="${CUSTOM_KEY_FILE:-${CERT_DIR}/custom.key}"
if [ -n "${TLS_SNI}" ] && ! is_valid_domain "${TLS_SNI}"; then
  echo "[custom] 警告：TLS_SNI='${TLS_SNI}' 格式不合法，回退为自动选择" >&2
  TLS_SNI=""
fi
if [ -z "${TLS_SNI}" ] && [ -s "${CUSTOM_CERT_FILE}" ] && [ -s "${CUSTOM_KEY_FILE}" ]; then
  extracted_sni=$(openssl x509 -noout -ext subjectAltName -in "${CUSTOM_CERT_FILE}" 2>/dev/null | grep -Eo 'DNS:[A-Za-z0-9.*-]+' | head -n1 | sed 's/^DNS://; s/^\*\./www./')
  if [ -z "${extracted_sni}" ]; then
    extracted_sni=$(openssl x509 -noout -subject -in "${CUSTOM_CERT_FILE}" 2>/dev/null | sed -n 's/.*CN[[:space:]]*=[[:space:]]*\([A-Za-z0-9.*-]\+\).*/\1/p' | sed 's/^\*\./www./')
  fi
  if is_valid_domain "${extracted_sni}"; then
    TLS_SNI="${extracted_sni}"
  fi
fi
if [ -z "${TLS_SNI}" ]; then
  t_idx=$(( $(hex_to_uint "$(derive_hex tls_sni)") % POOL_SIZE ))
  if [ "${REAL_SNI_POOL[$t_idx]}" = "${REALITY_SNI}" ]; then
    t_idx=$(( (t_idx + 1) % POOL_SIZE ))
  fi
  TLS_SNI="${REAL_SNI_POOL[$t_idx]}"
fi
export TLS_SNI

# 3. Reality short_id、客户端浏览器指纹与 gRPC serviceName 去模板化
if [ -n "${REALITY_SHORT_ID}" ]; then
  if [[ ! "${REALITY_SHORT_ID}" =~ ^[0-9a-fA-F]{2,16}$ ]] || [ $(( ${#REALITY_SHORT_ID} % 2 )) -ne 0 ]; then
    echo "[custom] 警告：REALITY_SHORT_ID='${REALITY_SHORT_ID}' 需为 2~16 位偶数长度十六进制，已自动回退派生值" >&2
    REALITY_SHORT_ID=""
  else
    REALITY_SHORT_ID=$(tr '[:upper:]' '[:lower:]' <<< "${REALITY_SHORT_ID}")
  fi
fi
if [ -z "${REALITY_SHORT_ID}" ]; then
  REALITY_SHORT_ID=$(derive_hex "reality_sid" | cut -c1-8)
fi
export REALITY_SHORT_ID

case "${REALITY_FP}" in
  chrome|firefox|safari|ios|android|edge|360|qq|random|randomized) ;;
  "") REALITY_FP="chrome" ;;
  *)
    echo "[custom] 警告：未知 REALITY_FP='${REALITY_FP}'，回退为 chrome" >&2
    REALITY_FP="chrome"
    ;;
esac
export REALITY_FP

if [ -n "${GRPC_SERVICE_NAME}" ] && [[ ! "${GRPC_SERVICE_NAME}" =~ ^[A-Za-z0-9_.-]{1,32}$ ]]; then
  echo "[custom] 警告：GRPC_SERVICE_NAME 格式不合法，已自动回退派生值" >&2
  GRPC_SERVICE_NAME=""
fi
if [ -z "${GRPC_SERVICE_NAME}" ]; then
  GRPC_SERVICE_NAME="svc$(derive_hex grpc_svc | cut -c1-6)"
fi
export GRPC_SERVICE_NAME

# 4. 本地 Nginx 端口与全协议独立/离散端口分配
RAW_NGINX_PORT="${PORT_NGINX:-${START_PORT:-8800}}"
if [[ ! "${RAW_NGINX_PORT}" =~ ^[0-9]+$ ]] || [ "${RAW_NGINX_PORT}" -lt 100 ] || [ "${RAW_NGINX_PORT}" -gt 65000 ]; then
  RAW_NGINX_PORT=8800
fi
PORT_NGINX="${RAW_NGINX_PORT}"
START_PORT="${PORT_NGINX}"
export PORT_NGINX START_PORT

# 记录已占用的 TCP/UDP 端口及全量端口（预留 PORT_NGINX..PORT_NGINX+20 给本地回环 WS 与临时隧道 metrics）
USED_TCP=" 22 "
USED_UDP=" 53 123 "
ALL_PORTS=( "${PORT_NGINX}" )
for (( offset=0; offset<=20; offset++ )); do
  USED_TCP+="$(( PORT_NGINX + offset )) "
done

proto_transport() {
  case "$1" in
    HYSTERIA2|TUIC) echo "udp" ;;
    SHADOWSOCKS|SNELL) echo "both" ;;
    *) echo "tcp" ;;
  esac
}

port_conflicts_transport() {
  local p="$1" trans="$2"
  if [[ "$trans" == "tcp" || "$trans" == "both" ]] && [[ "$USED_TCP" == *" ${p} "* ]]; then
    return 0
  fi
  if [[ "$trans" == "udp" || "$trans" == "both" ]] && [[ "$USED_UDP" == *" ${p} "* ]]; then
    return 0
  fi
  return 1
}

register_port() {
  local p="$1" trans="$2"
  if [[ "$trans" == "tcp" || "$trans" == "both" ]]; then
    USED_TCP+="${p} "
  fi
  if [[ "$trans" == "udp" || "$trans" == "both" ]]; then
    USED_UDP+="${p} "
  fi
  ALL_PORTS+=( "${p}" )
}

is_far_enough() {
  local candidate="$1" min_gap="$2" existing diff
  for existing in "${ALL_PORTS[@]}"; do
    diff=$(( candidate > existing ? candidate - existing : existing - candidate ))
    if [ "${diff}" -lt "${min_gap}" ]; then
      return 1
    fi
  done
  return 0
}

PUBLIC_PROTOCOLS=(
  XTLS_REALITY
  HYSTERIA2
  TUIC
  SHADOWTLS
  SHADOWSOCKS
  TROJAN
  H2_REALITY
  GRPC_REALITY
  ANYTLS
  SNELL
)

# 第一遍：校验并锁定用户显式指定的协议端口
for proto in "${PUBLIC_PROTOCOLS[@]}"; do
  [ "${!proto}" != "true" ] && continue
  port_var="PORT_${proto}"
  val="${!port_var}"
  [ -z "${val}" ] && continue

  trans=$(proto_transport "${proto}")
  if [[ ! "${val}" =~ ^[0-9]+$ ]] || [ "${val}" -lt 1 ] || [ "${val}" -gt 65535 ]; then
    echo "[custom] 警告：${port_var}='${val}' 超出有效端口范围 (1-65535)，将自动分配离散端口" >&2
    printf -v "${port_var}" '%s' ""
  elif port_conflicts_transport "${val}" "${trans}"; then
    echo "[custom] 警告：${port_var}='${val}' 与其他已分配同层端口冲突，将自动分配离散端口" >&2
    printf -v "${port_var}" '%s' ""
  else
    register_port "${val}" "${trans}"
    export "${port_var}=${val}"
  fi
done

# 第二遍：为已开启但端口留空的协议，基于 UUID 确定性派生非连续离散端口 (12000~61999，间隔 >= 500)
for proto in "${PUBLIC_PROTOCOLS[@]}"; do
  [ "${!proto}" != "true" ] && continue
  port_var="PORT_${proto}"
  [ -n "${!port_var}" ] && continue

  trans=$(proto_transport "${proto}")
  chosen=""
  for (( attempt=0; attempt<=200; attempt++ )); do
    min_gap=500
    [ "${attempt}" -gt 100 ] && min_gap=50
    candidate=$(( 12000 + ($(hex_to_uint "$(derive_hex "port_${proto}_${attempt}")") % 50000) ))
    if ! port_conflicts_transport "${candidate}" "${trans}" && is_far_enough "${candidate}" "${min_gap}"; then
      chosen="${candidate}"
      break
    fi
  done

  register_port "${chosen}" "${trans}"
  export "${port_var}=${chosen}"
done

# 5. 准备去模板化 ~10 年免维护 TLS 证书（优先自有真证书 -> 其次持久化复用 -> 首次生成）
TARGET_CERT="${CERT_DIR}/cert.pem"
TARGET_KEY="${CERT_DIR}/private.key"

if [ -s "${CUSTOM_CERT_FILE}" ] && [ -s "${CUSTOM_KEY_FILE}" ]; then
  cp -f "${CUSTOM_CERT_FILE}" "${TARGET_CERT}"
  cp -f "${CUSTOM_KEY_FILE}" "${TARGET_KEY}"
  chmod 600 "${TARGET_KEY}"
  echo "[custom] 已启用用户挂载的自有证书 (SNI: ${TLS_SNI})"
else
  need_regen=true
  if [ -s "${TARGET_CERT}" ] && [ -s "${TARGET_KEY}" ]; then
    subj_line=$(openssl x509 -noout -subject -in "${TARGET_CERT}" 2>/dev/null || true)
    san_text=$(openssl x509 -noout -ext subjectAltName -in "${TARGET_CERT}" 2>/dev/null || true)
    # 非原版 mozilla.org 模板、SAN 匹配当前 TLS_SNI 且剩余有效期 > 30 天时直接复用
    if ! grep -Eq 'CN[[:space:]]*=[[:space:]]*mozilla\.org' <<< "${subj_line}" \
       && grep -Fq "DNS:${TLS_SNI}" <<< "${san_text}" \
       && openssl x509 -checkend 2592000 -noout -in "${TARGET_CERT}" 2>/dev/null; then
      need_regen=false
      echo "[custom] 复用已持久化的 TLS 证书 (SNI: ${TLS_SNI})"
    fi
  fi

  if [ "${need_regen}" = "true" ]; then
    # 确定性 ~10 年有效期 (3400~3800 天)，避开固定 36500 天脚本特征，同时十年免续期
    CERT_DAYS=$(( 3400 + ($(hex_to_uint "$(derive_hex cert_days)") % 401) ))
    if ! [ -s "${TARGET_KEY}" ] || ! openssl pkey -in "${TARGET_KEY}" -noout >/dev/null 2>&1; then
      openssl ecparam -genkey -name prime256v1 -noout -out "${TARGET_KEY}"
      chmod 600 "${TARGET_KEY}"
    fi
    tmp_openssl_cnf=$(mktemp)
    cat > "${tmp_openssl_cnf}" << EOF
[req]
distinguished_name = dn
x509_extensions = v3_ext
prompt = no

[dn]
CN = ${TLS_SNI}

[v3_ext]
subjectAltName = DNS:${TLS_SNI}
EOF
    openssl req -new -x509 -days "${CERT_DAYS}" -key "${TARGET_KEY}" -out "${TARGET_CERT}" -config "${tmp_openssl_cnf}" >/dev/null 2>&1
    rm -f "${tmp_openssl_cnf}"
    echo "[custom] 已生成去模板化 TLS 证书 (SNI: ${TLS_SNI}, 有效期: ${CERT_DAYS} 天)"
  fi
fi
