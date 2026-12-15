#!/usr/bin/env bash
# 分层判断到某台主机的 SSH 链路卡在哪一层。只读，不改任何配置。
# 用法：check.sh [<别名>]        别名默认 ubuntu（或环境变量 REMOTE_DEV_ALIAS）
# 退出码：0 能免密登录；1 不能（输出里写明卡在哪一层和下一步）；2 用法错误。
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/common.sh"

ALIAS="${1:-${REMOTE_DEV_ALIAS:-ubuntu}}"
case "$ALIAS" in -h|--help) sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//'; exit 0;; -*) echo "未知参数：$ALIAS" >&2; exit 2;; esac

echo "== 1. SSH 别名 =="
if ! rd_has_alias "$ALIAS"; then
  echo "不通：$RD_CFG 里没有 Host ${ALIAS}。按“新机配置.md”先配别名。"
  exit 1
fi
ADDR="$(rd_resolved "$ALIAS" hostname)"; USERNAME="$(rd_resolved "$ALIAS" user)"; JUMP="$(rd_resolved "$ALIAS" proxyjump)"
echo "通：$ALIAS → $USERNAME@$ADDR${JUMP:+（经跳板 ${JUMP}）}"

if [ -n "$JUMP" ]; then
  echo
  echo "== 2. 跳板 $JUMP =="
  if rd_ssh -n -o BatchMode=yes -o ConnectTimeout=12 "$JUMP" true 2>/dev/null; then
    echo "通：跳板能免密登录。"
  else
    echo "不通：跳板 $JUMP 登录失败。先对跳板运行：$0 $JUMP"
    exit 1
  fi
else
  echo
  echo "== 2. Tailscale =="
  case "$ADDR" in
    100.*)
      if TS="$(rd_ts)"; then
        ST="$("$TS" status 2>&1)"
        if printf '%s\n' "$ST" | grep -q "^$ADDR[[:space:]]"; then
          LINE="$(printf '%s\n' "$ST" | grep "^$ADDR[[:space:]]" | head -n 1)"
          echo "对端在本机的 Tailscale 网络里：$(printf '%s' "$LINE" | awk '{ $1=""; print }' | sed 's/^ //')"
          case "$LINE" in *offline*) echo "不通：对端显示离线。确认那台机器已开机、Tailscale 在运行。";; esac
        else
          echo "不通：tailscale status 里没有 ${ADDR}。本机没登录 Tailscale、登录了别的账号，或地址写错。"
          printf '%s\n' "$ST" | head -n 3
        fi
        if "$TS" ping --tsmp --c 2 --timeout 5s "$ADDR" >/dev/null 2>&1; then
          echo "通：Tailscale 层探测（tsmp）有应答。"
          TSMP=ok
        else
          echo "不通：Tailscale 层探测（tsmp）没有应答。"
          TSMP=fail
        fi
      else
        echo "本机找不到 tailscale 命令行。地址是 Tailscale 网段，先安装并登录 Tailscale。"
      fi
      ;;
    *) echo "跳过：$ADDR 不是 Tailscale 地址。";;
  esac

  echo
  echo "== 3. 网络层 =="
  if ping -c 2 -t 4 "$ADDR" >/dev/null 2>&1 || ping -c 2 -W 2 "$ADDR" >/dev/null 2>&1; then echo "通：ICMP ping。"; else echo "不通：ICMP ping（有的主机禁 ping，以 22 端口为准）。"; fi
  PORT="$(rd_resolved "$ALIAS" port)"; PORT="${PORT:-22}"
  if nc -z -G 6 "$ADDR" "$PORT" >/dev/null 2>&1 || nc -z -w 6 "$ADDR" "$PORT" >/dev/null 2>&1; then
    echo "通：TCP $PORT 端口。"
  else
    echo "不通：TCP $PORT 端口。"
    if [ "${TSMP:-}" = ok ]; then
      echo "  Tailscale 层通而端口不通：多见于对端是虚拟机且虚拟网络被重置，或对端 sshd 没起来 / 没监听这个地址。见“故障排查.md”速查表和第 1 条。"
    fi
  fi
fi

echo
echo "== 4. SSH 免密登录 =="
T0="$(date +%s)"
OUTPUT="$(rd_ssh -n -o BatchMode=yes -o ConnectTimeout=15 "$ALIAS" 'echo RD_OK' 2>&1)"
T1="$(date +%s)"
if printf '%s' "$OUTPUT" | grep -q RD_OK; then
  echo "通：免密登录成功，用时约 $((T1-T0)) 秒。"
  exit 0
fi
echo "不通：$(printf '%s' "$OUTPUT" | LC_ALL=C tr -d '\r' | tail -n 1)"
case "$OUTPUT" in
  *"Permission denied"*) echo "  本机公钥还没有登记到对端。按“新机配置.md”第三步登记。";;
  *"Host key verification failed"*) echo "  对端主机密钥与 known_hosts 里的记录不一致。先向用户确认对端是否重装或换过机器，再决定是否更新 known_hosts。";;
  *"timed out"*|*"No route to host"*|*"Connection refused"*|*"Could not resolve"*|*"closed by"*) echo "  链路问题。对照上面各层结果，见“故障排查.md”。";;
esac
exit 1
