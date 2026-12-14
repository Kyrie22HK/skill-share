#!/usr/bin/env bash
# 在 Windows 主机上执行一段 PowerShell 脚本，输出按 UTF-8 返回，不混入进度信息。
# 用法：winps.sh <别名> <脚本文件.ps1>      或      winps.sh <别名> -   （脚本从标准输入读）
# 说明：脚本转成 UTF-16LE base64 后用 powershell -EncodedCommand 执行，引号和中文不需要转义。
#       脚本很长（编码后超过约 7000 字符）时命令行放不下，改为先 scp 脚本过去再用 -File 执行。
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/common.sh"

if [ $# -ne 2 ]; then sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; fi
ALIAS="$1"
if [ "$2" = "-" ]; then BODY="$(cat)"; else BODY="$(cat "$2")" || exit 2; fi

PRE='[Console]::OutputEncoding=[Text.Encoding]::UTF8; $ProgressPreference="SilentlyContinue"; $ErrorActionPreference="Stop";'
B64="$(rd_ps_b64 "$PRE
$BODY")"
if [ "${#B64}" -gt 7000 ]; then
  echo "脚本编码后 ${#B64} 字符，超过命令行长度。改用：scp 脚本到 Windows，再 ssh $ALIAS powershell -NoProfile -ExecutionPolicy Bypass -File <路径>" >&2
  exit 2
fi
rd_ssh -o BatchMode=yes -o ConnectTimeout=20 "$ALIAS" "powershell -NoProfile -EncodedCommand $B64" </dev/null | LC_ALL=C tr -d '\r'
exit "${PIPESTATUS[0]}"
