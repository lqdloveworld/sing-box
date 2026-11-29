#!/usr/bin/env bash
set -e

# 若为手动更新 sing-box 内核指令 (docker exec -it sing-box bash init.sh -v)，直接调用原版脚本
if [[ "$1" == "-v" || "$1" == "-V" ]]; then
  exec /sing-box/init.sh "$@"
fi

# 在不修改原版 /sing-box/init.sh 源码的前提下，在最后的 exec /init 之前注入自定义订阅增强逻辑
sed 's#^[[:space:]]*exec /init$#/sing-box/custom/custom_enhance.sh\n    exec /init#' /sing-box/init.sh > /tmp/wrapped_init.sh
if ! grep -q '/sing-box/custom/custom_enhance.sh' /tmp/wrapped_init.sh; then
  echo "[custom] 警告：未匹配到标准 exec /init 入口，回退至原版启动流程" >&2
  exec /sing-box/init.sh "$@"
fi

chmod +x /tmp/wrapped_init.sh
exec /tmp/wrapped_init.sh "$@"
