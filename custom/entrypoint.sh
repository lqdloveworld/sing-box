#!/usr/bin/env bash
# 容器启动入口：在不修改原版 /sing-box/init.sh 源码的前提下注入端口离散化、去模板化证书与防探测增强
set -e

WORK_DIR="${WORK_DIR:-/sing-box}"
CUSTOM_DIR="${CUSTOM_DIR:-${WORK_DIR}/custom}"
ORIG_INIT="${ORIG_INIT:-${WORK_DIR}/init.sh}"
WRAPPED_INIT="${WRAPPED_INIT:-/tmp/wrapped_init.sh}"

# 若为手动更新 sing-box 内核指令 (docker exec -it sing-box bash init.sh -v)，直接调用原版脚本
if [[ "$1" == "-v" || "$1" == "-V" ]]; then
  exec "${ORIG_INIT}" "$@"
fi

# 1. 前置初始化：确定性 UUID、各协议独立/离散端口、真实白名单 SNI 与去模板化 ~10 年证书
# shellcheck source=/dev/null
source "${CUSTOM_DIR}/prepare_env.sh"

# 2. 生成运行时包装脚本（保持原版 /sing-box/init.sh 文件 100% 未修改，后续同步上游零冲突）
CUSTOM_DIR="${CUSTOM_DIR}" awk '
  # 工具函数：字面量全量替换（避免 awk sub/gsub 中 & 的特殊含义）
  function replace_all(str, target, repl,    pos, out, tlen) {
    out = ""
    tlen = length(target)
    if (tlen == 0) return str
    while ((pos = index(str, target)) > 0) {
      out = out substr(str, 1, pos - 1) repl
      str = substr(str, pos + tlen)
    }
    return out str
  }

  {
    sub(/\r$/, "")
    line = $0

    # (a) 保护前置已生成的去模板化证书或用户挂载的自有真证书不被原版 100 年 mozilla.org 模板覆盖
    if (line ~ /openssl (ecparam|req) / && line ~ /\/cert\/(private\.key|cert\.pem)/) {
      sub(/^[[:space:]]*/, "&[ -s \"${WORK_DIR}/cert/cert.pem\" ] || ", line)
    }

    # (b) 持久化复用自动生成的 Reality 密钥对（避免未填 REALITY_PRIVATE 时重建容器导致公钥变化）
    if (index(line, "sing-box generate reality-keypair") > 0) {
      line = "    local _ID_ENV=\"${WORK_DIR}/cert/.custom_identity.env\"; " \
             "local _SAVED_PRIV=$(sed -n \"s/^SAVED_REALITY_PRIVATE=\\([A-Za-z0-9_-]\\{43\\}\\)$/\\1/p\" \"$_ID_ENV\" 2>/dev/null | head -n1); " \
             "local _SAVED_PUB=$(sed -n \"s/^SAVED_REALITY_PUBLIC=\\([A-Za-z0-9_-]\\{43\\}\\)$/\\1/p\" \"$_ID_ENV\" 2>/dev/null | head -n1); " \
             "if [[ -n \"$_SAVED_PRIV\" && -n \"$_SAVED_PUB\" ]]; then REALITY_PRIVATE=\"$_SAVED_PRIV\"; local REALITY_PUBLIC=\"$_SAVED_PUB\"; " \
             "else local REALITY_KEYPAIR=$(${WORK_DIR}/sing-box generate reality-keypair) && REALITY_PRIVATE=$(awk '\''/PrivateKey/{print $NF}'\'' <<< \"$REALITY_KEYPAIR\") && local REALITY_PUBLIC=$(awk '\''/PublicKey/{print $NF}'\'' <<< \"$REALITY_KEYPAIR\"); " \
             "grep -Ev \"^SAVED_REALITY_(PRIVATE|PUBLIC)=\" \"$_ID_ENV\" > \"${_ID_ENV}.tmp\" 2>/dev/null || true; mv -f \"${_ID_ENV}.tmp\" \"$_ID_ENV\" 2>/dev/null || true; " \
             "printf \"SAVED_REALITY_PRIVATE=%s\\nSAVED_REALITY_PUBLIC=%s\\n\" \"$REALITY_PRIVATE\" \"$REALITY_PUBLIC\" >> \"$_ID_ENV\"; fi"
    }

    # (c) 允许环境变量 PORT_<协议> 覆盖原版连续递增的 $PORT
    while (match(line, /PORT_[A-Z0-9_]+=\$PORT/)) {
      matched = substr(line, RSTART, RLENGTH)
      split(matched, kv, "=")
      vname = kv[1]
      line = substr(line, 1, RSTART - 1) vname "=${" vname ":-$PORT}" substr(line, RSTART + RLENGTH)
    }

    # (d) 区分本地证书协议 (TLS_SNI) 与 Reality/ShadowTLS 协议 (REALITY_SNI)，替换硬编码 addons.mozilla.org
    if (index(line, "addons.mozilla.org") > 0) {
      if (index(line, "SELF_SIGNED_FINGERPRINT") > 0 || index(line, "CERT_URL_") > 0) {
        line = replace_all(line, "addons.mozilla.org", "${TLS_SNI}")
      } else {
        line = replace_all(line, "addons.mozilla.org", "${REALITY_SNI}")
      }
    }

    # (e) 注入非空 REALITY_SHORT_ID、主流浏览器指纹 REALITY_FP 与随机化 GRPC_SERVICE_NAME
    line = replace_all(line, "short-id: \\\"\\\"", "short-id: \\\"${REALITY_SHORT_ID}\\\"")
    line = replace_all(line, "short-id: \"\"", "short-id: \"${REALITY_SHORT_ID}\"")
    line = replace_all(line, "\\\"short_id\\\":\\\"\\\"", "\\\"short_id\\\":\\\"${REALITY_SHORT_ID}\\\"")
    line = replace_all(line, "\\\"short_id\\\": \\\"\\\"", "\\\"short_id\\\": \\\"${REALITY_SHORT_ID}\\\"")
    line = replace_all(line, "pbk=${REALITY_PUBLIC}", "pbk=${REALITY_PUBLIC}&sid=${REALITY_SHORT_ID}")
    line = replace_all(line, "\\\"PublicKey\\\":\\\"${REALITY_PUBLIC}\\\"", "\\\"PublicKey\\\":\\\"${REALITY_PUBLIC}\\\",\\\"ShortId\\\":\\\"${REALITY_SHORT_ID}\\\"")

    line = replace_all(line, "client-fingerprint: firefox", "client-fingerprint: ${REALITY_FP}")
    line = replace_all(line, "fp=firefox", "fp=${REALITY_FP}")
    line = replace_all(line, "\\\"Fingerprint\\\":\\\"firefox\\\"", "\\\"Fingerprint\\\":\\\"${REALITY_FP}\\\"")
    line = replace_all(line, "\\\"fingerprint\\\":\\\"firefox\\\"", "\\\"fingerprint\\\":\\\"${REALITY_FP}\\\"")
    line = replace_all(line, "\\\"fingerprint\\\": \\\"firefox\\\"", "\\\"fingerprint\\\": \\\"${REALITY_FP}\\\"")

    line = replace_all(line, "\"service_name\": \"grpc\"", "\"service_name\": \"${GRPC_SERVICE_NAME}\"")
    line = replace_all(line, "\\\"service_name\\\": \\\"grpc\\\"", "\\\"service_name\\\": \\\"${GRPC_SERVICE_NAME}\\\"")
    line = replace_all(line, "grpc-service-name: \\\"grpc\\\"", "grpc-service-name: \\\"${GRPC_SERVICE_NAME}\\\"")
    line = replace_all(line, "path=grpc&obfs=grpc", "path=${GRPC_SERVICE_NAME}&obfs=grpc")
    line = replace_all(line, "type=grpc&serviceName=grpc", "type=grpc&serviceName=${GRPC_SERVICE_NAME}")

    # (f) 修复临时隧道模式 metrics 绑定 0.0.0.0 暴露公网的隐患
    line = replace_all(line, "--metrics 0.0.0.0:", "--metrics 127.0.0.1:")

    # (g) 推迟首次 cat list 到 custom_enhance.sh 追加移动端链接与端口放行清单之后，避免日志打印半成品
    if (line ~ /^[[:space:]]*cat \$\{WORK_DIR\}\/list[[:space:]]*$/) {
      line = "  : # list 输出由 custom_enhance.sh 完成后统一打印"
    }

    # (h) 在最终启动 s6 (/init) 前执行自定义增强与端口清单生成脚本
    if (line ~ /^[[:space:]]*exec \/init[[:space:]]*$/) {
      print "    \"" ENVIRON["CUSTOM_DIR"] "/custom_enhance.sh\""
      print "    [ \"${CUSTOM_TEST_ONLY}\" = \"1\" ] && exit 0"
    }

    print line
  }
' "${ORIG_INIT}" > "${WRAPPED_INIT}"

if ! grep -q 'custom_enhance.sh' "${WRAPPED_INIT}"; then
  echo "[custom] 警告：未匹配到标准 exec /init 入口，回退至原版启动流程" >&2
  exec "${ORIG_INIT}" "$@"
fi

chmod +x "${WRAPPED_INIT}"
exec "${WRAPPED_INIT}" "$@"
