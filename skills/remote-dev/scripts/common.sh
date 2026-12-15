#!/usr/bin/env bash
# 公共函数，由同目录脚本 source，不单独运行。兼容 macOS 自带的 bash 3.2。

# 默认读写 ~/.ssh/config；设置 RD_SSH_CONFIG 可改用另一份配置文件（隔离测试用）。
RD_CFG="${RD_SSH_CONFIG:-$HOME/.ssh/config}"

rd_ssh() {
  if [ -n "${RD_SSH_CONFIG:-}" ]; then ssh -F "$RD_SSH_CONFIG" "$@"; else ssh "$@"; fi
}

# 输出 tailscale 命令行的路径；找不到返回 1。设置 RD_TS_BIN 时只认这个路径（隔离测试用）。
rd_ts() {
  local p
  if [ -n "${RD_TS_BIN:-}" ]; then
    if [ -x "$RD_TS_BIN" ]; then printf '%s\n' "$RD_TS_BIN"; return 0; fi
    return 1
  fi
  if command -v tailscale >/dev/null 2>&1; then command -v tailscale; return 0; fi
  for p in /Applications/Tailscale.app/Contents/MacOS/Tailscale /usr/local/bin/tailscale /opt/homebrew/bin/tailscale; do
    if [ -x "$p" ]; then printf '%s\n' "$p"; return 0; fi
  done
  return 1
}

# $1=别名。配置文件里有同名 Host 行返回 0。
rd_has_alias() {
  [ -f "$RD_CFG" ] || return 1
  awk -v a="$1" 'tolower($1)=="host" { for (i=2;i<=NF;i++) if ($i==a) f=1 } END { exit f?0:1 }' "$RD_CFG"
}

# $1=别名 $2=字段（hostname / user / proxyjump）。输出 ssh 实际解析出的值。
rd_resolved() {
  rd_ssh -G "$1" 2>/dev/null | awk -v k="$2" '$1==k { print $2; exit }'
}

# $1=文本。转成 powershell -EncodedCommand 需要的 UTF-16LE base64（单行）。
rd_ps_b64() {
  printf '%s' "$1" | iconv -f UTF-8 -t UTF-16LE | base64 | tr -d '\n'
}
