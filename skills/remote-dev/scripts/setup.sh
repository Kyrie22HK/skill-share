#!/usr/bin/env bash
# 新电脑首次配置：SSH 密钥、~/.ssh/config 别名、公钥登记。不保存也不代输任何密码。
# 用法：
#   setup.sh status [--alias ubuntu] [--key <私钥路径>]
#       只读。报告新电脑配置做到了哪一步、下一步做什么。退出码 0 必做步骤都已完成，1 还有未完成的。
#   setup.sh peers
#       列出本机 Tailscale 网络里的机器，用来确认开发机的机器名和地址。
#   setup.sh dev --host <机器名或地址> --user <账户> [--alias ubuntu] [--key <私钥路径>]
#       没有密钥时生成一把 ed25519 密钥，写开发机别名，测试免密登录。
#   setup.sh hosts [--alias ubuntu] [--key <私钥路径>]
#       读开发机上的 ~/.config/remote-dev/hosts.conf，补写其余主机的别名并逐个测试。
#   setup.sh authorize <目标别名> (--via <已能登录的别名> | --direct) [--alias ubuntu] [--key <私钥路径>] [--file <对端密钥文件>]
#       把本机公钥登记到目标主机。--via：经一台已经能登录目标的主机转一道（一般就是开发机）；
#       --direct：直接连目标，会提示输入密码，由用户在自己的终端里运行。
#   setup.sh pubkey [--key <私钥路径>]
#       打印本机公钥。
# 已存在的密钥和别名不覆盖；写 ~/.ssh/config 之前先备份。
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/common.sh"

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

KEYFILE="$HOME/.ssh/id_ed25519"
DEV="${REMOTE_DEV_ALIAS:-ubuntu}"
BACKED_UP=0

ensure_key() {
  if [ -f "$KEYFILE" ]; then
    echo "密钥已存在，不重新生成：$KEYFILE"
  else
    mkdir -p "$(dirname "$KEYFILE")" && chmod 700 "$(dirname "$KEYFILE")"
    ssh-keygen -q -t ed25519 -N "" -C "$(hostname -s 2>/dev/null || hostname)" -f "$KEYFILE" || { echo "生成密钥失败" >&2; exit 1; }
    echo "已生成密钥（无口令）：$KEYFILE"
  fi
  [ -f "$KEYFILE.pub" ] || ssh-keygen -y -f "$KEYFILE" > "$KEYFILE.pub"
}

# $1=别名 $2=地址 $3=账户 $4=跳板别名（可空）。返回 0 已写入或已一致，1 已有同名别名但指向不同（不改）。
add_block() {
  local a="$1" addr="$2" user="$3" jump="$4" disp cur_h cur_u
  case "$KEYFILE" in "$HOME"/*) disp="~${KEYFILE#$HOME}";; *) disp="$KEYFILE";; esac
  if rd_has_alias "$a"; then
    cur_h="$(rd_resolved "$a" hostname)"; cur_u="$(rd_resolved "$a" user)"
    if [ "$cur_h" = "$addr" ] && [ "$cur_u" = "$user" ]; then
      echo "别名 $a 已存在且一致（$user@${addr}），不改动。"
      return 0
    fi
    echo "别名 $a 已存在但指向 $cur_u@${cur_h}，期望 $user@${addr}。没有改动，请向用户确认后手工处理 ${RD_CFG}。"
    return 1
  fi
  mkdir -p "$(dirname "$RD_CFG")" && chmod 700 "$(dirname "$RD_CFG")"
  if [ -s "$RD_CFG" ] && [ "$BACKED_UP" = 0 ]; then
    cp -p "$RD_CFG" "$RD_CFG.bak-remote-dev-$(date +%Y%m%d%H%M%S)" && BACKED_UP=1
  fi
  {
    printf '\nHost %s\n    HostName %s\n    User %s\n' "$a" "$addr" "$user"
    [ -n "$jump" ] && printf '    ProxyJump %s\n' "$jump"
    printf '    IdentityFile %s\n    ServerAliveInterval 30\n' "$disp"
  } >> "$RD_CFG"
  chmod 600 "$RD_CFG"
  echo "已写入别名 $a → $user@$addr${jump:+（经 ${jump}）}"
  return 0
}

# $1=别名。返回 0 能免密登录。
test_login() {
  local a="$1" out
  out="$(rd_ssh -n -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new "$a" 'echo RD_OK' 2>&1)"
  if printf '%s' "$out" | grep -q RD_OK; then echo "免密登录成功：$a"; return 0; fi
  echo "免密登录失败：$a —— $(printf '%s' "$out" | LC_ALL=C tr -d '\r' | tail -n 1)"
  case "$out" in
    *"Permission denied"*) return 10;;
    *) return 11;;
  esac
}

print_register_help() {
  local a="$1"
  cat <<TXT

本机公钥还没有登记到 ${a}。任选一种方式登记，密码由用户自己输入：
  A. 用户在自己的终端窗口里执行（会提示输入 $(rd_resolved "$a" user)@$(rd_resolved "$a" hostname) 的登录密码）：
       ssh-copy-id -i $KEYFILE.pub $a
  B. 在另一台已经能登录 $a 的电脑上执行，把下面这行公钥追加进去：
       echo '$(cat "$KEYFILE.pub")' | ssh $a 'cat >> ~/.ssh/authorized_keys'
登记后运行：$HERE/check.sh $a
TXT
}

# 只读：按“新机配置.md”的步骤报告做到了哪一步，并给出下一步。返回 0 必做步骤都已完成，1 还有未完成的。
cmd_status() {
  local ts n addr="" user="" out="" last proj="" hosts="" a okh="" miss="" what next="" todo=0 login=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --alias) DEV="${2:-}"; shift 2;;
      --key) KEYFILE="${2:-}"; shift 2;;
      *) usage;;
    esac
  done
  [ -n "$DEV" ] || usage
  echo "新电脑配置进度（开发机别名：${DEV}）"

  # 有别名时试一次免密登录，同一次连接里读档案。
  if rd_has_alias "$DEV"; then
    addr="$(rd_resolved "$DEV" hostname)"; user="$(rd_resolved "$DEV" user)"
    out="$(rd_ssh -n -o BatchMode=yes -o ConnectTimeout=15 "$DEV" 'echo RD_OK; d="$HOME/.config/remote-dev"; if [ -f "$d/projects.tsv" ]; then echo "RD_PROJ=$(grep -v "^[[:space:]]*#" "$d/projects.tsv" | grep -v "^@" | grep -c "|")"; else echo "RD_PROJ=none"; fi; if [ -f "$d/hosts.conf" ]; then echo "RD_HOSTS=$(grep -v "^[[:space:]]*#" "$d/hosts.conf" | grep "|" | cut -d"|" -f1 | tr "\n" " ")"; fi' 2>&1 | LC_ALL=C tr -d '\r')"
    case "$out" in *RD_OK*) login=1;; esac
    proj="$(printf '%s\n' "$out" | sed -n 's/^RD_PROJ=//p' | head -n 1)"
    hosts="$(printf '%s\n' "$out" | sed -n 's/^RD_HOSTS=//p' | head -n 1)"
  fi

  if ts="$(rd_ts)" && "$ts" status >/dev/null 2>&1; then
    n="$("$ts" status 2>/dev/null | awk '$1 ~ /^[0-9]+\./' | wc -l | tr -d ' ')"
    echo "[完成]   一、Tailscale：已安装并登录，网络里有 ${n} 台机器（含本机）。"
  elif [ -n "$addr" ] && ! printf '%s' "$addr" | grep -q '^100\.'; then
    echo "[跳过]   一、Tailscale：开发机地址 ${addr} 不是 Tailscale 地址。"
  else
    if rd_ts >/dev/null 2>&1; then what="已安装，但没有运行或没有登录"; else what="没有安装（找不到 tailscale 命令行）"; fi
    echo "[未完成] 一、Tailscale：${what}。"
    todo=1; [ -n "$next" ] || next="请用户安装并打开 Tailscale，登录开发机所在的那个账号；之后运行 $0 peers，列表里要有开发机。"
  fi

  if [ -n "$addr" ] && { [ -f "$KEYFILE" ] || [ "$login" = 1 ]; }; then
    echo "[完成]   二、密钥和别名：${DEV} → ${user}@${addr}。"
  else
    if [ -f "$KEYFILE" ]; then what="密钥已有"; else what="还没有密钥"; fi
    if [ -n "$addr" ]; then what="${what}，别名已有"; else what="${what}，${RD_CFG} 里还没有 Host ${DEV}"; fi
    echo "[未完成] 二、密钥和别名：${what}。"
    todo=1; [ -n "$next" ] || next="向用户确认哪一台是开发机、登录账户是什么，运行 $0 dev --host <机器名或地址> --user <账户>。"
  fi

  if [ "$login" = 1 ]; then
    echo "[完成]   三、公钥登记：能免密登录开发机。"
  elif [ -z "$addr" ]; then
    echo "[未完成] 三、公钥登记：先完成第二步。"
    todo=1
  else
    last="$(printf '%s\n' "$out" | tail -n 1)"
    todo=1
    case "$out" in
      *"Permission denied"*)
        echo "[未完成] 三、公钥登记：本机公钥还没有登记到开发机。"
        [ -n "$next" ] || next="运行 $0 dev --host ${addr} --user ${user} 取得登记公钥的两种做法，请用户任选一种执行（密码由用户自己输入）；之后运行 $HERE/check.sh ${DEV}。";;
      *)
        echo "[未完成] 三、公钥登记：登录失败（${last}）。"
        [ -n "$next" ] || next="运行 $HERE/check.sh ${DEV} 判断卡在哪一层，再对照“故障排查.md”。";;
    esac
  fi

  if [ "$login" != 1 ]; then
    echo "[待查]   四、其余主机：能登录开发机之后才读得到档案。"
  elif [ -z "$hosts" ]; then
    echo "[跳过]   四、其余主机：档案里没有登记。"
  else
    for a in $hosts; do
      if rd_has_alias "$a"; then okh="${okh} ${a}"; else miss="${miss} ${a}"; fi
    done
    if [ -z "$miss" ]; then
      echo "[完成]   四、其余主机：别名已写入本机（${okh# }）；能否登录用 $HERE/check.sh <别名> 查。"
    else
      echo "[未完成] 四、其余主机：别名还没有写入本机（${miss# }）。"
      todo=1; [ -n "$next" ] || next="运行 $0 hosts 补写其余主机的别名并测试登录。"
    fi
  fi

  if [ "$login" != 1 ]; then
    echo "[待查]   五、个人档案：能登录开发机之后才读得到。"
  elif [ -z "$proj" ] || [ "$proj" = none ]; then
    echo "[可选]   五、个人档案：开发机上还没有建立。现在用工作区名就能启动项目；要用自己的口令词，按“新机配置.md”第五步建立。"
  else
    echo "[完成]   五、个人档案：登记了 ${proj} 个项目。"
  fi

  echo
  if [ "$todo" = 0 ]; then
    echo "必做步骤都已完成。看项目：$HERE/startup.sh --list；开工：对 AI 说“按启动协议启动xxx”。"
    return 0
  fi
  echo "下一步：${next}"
  return 1
}

cmd_peers() {
  local ts
  if ! ts="$(rd_ts)"; then echo "本机找不到 tailscale 命令行。先安装 Tailscale 并登录开发机所在的那个账号。"; return 1; fi
  if ! "$ts" status >/dev/null 2>&1; then echo "Tailscale 没有在运行或没有登录："; "$ts" status 2>&1 | head -n 3; return 1; fi
  echo "地址 | 机器名 | 系统 | 状态"
  "$ts" status 2>/dev/null | awk 'NF>=4 && $1 ~ /^[0-9]+\./ { st=$5; for (i=6;i<=NF;i++) st=st " " $i; printf "%s | %s | %s | %s\n", $1, $2, $4, st }'
}

cmd_dev() {
  local host="" user="" addr ts a rc
  while [ $# -gt 0 ]; do
    case "$1" in
      --host) host="${2:-}"; shift 2;;
      --user) user="${2:-}"; shift 2;;
      --alias) DEV="${2:-}"; shift 2;;
      --key) KEYFILE="${2:-}"; shift 2;;
      *) usage;;
    esac
  done
  [ -n "$host" ] && [ -n "$user" ] && [ -n "$DEV" ] || usage
  addr="$host"
  if ! printf '%s' "$host" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
    if ts="$(rd_ts)"; then
      a="$("$ts" ip -4 "$host" 2>/dev/null | head -n 1)"
      if printf '%s' "$a" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then addr="$a"; echo "Tailscale 机器名 $host → $addr"; fi
    fi
  fi
  ensure_key
  add_block "$DEV" "$addr" "$user" "" || return 1
  test_login "$DEV"; rc=$?
  if [ "$rc" = 10 ]; then print_register_help "$DEV"; return 1; fi
  if [ "$rc" != 0 ]; then echo "不是密钥问题。运行 $HERE/check.sh $DEV 判断卡在哪一层。"; return 1; fi
  echo "开发机别名 $DEV 配置完成。下一步：$0 hosts（补其余主机），$HERE/startup.sh --list（看项目）。"
}

# 输出开发机档案里的 hosts.conf（去掉注释和空行）。设置 RD_HOSTS_FILE 时改读本机的这份文件（档案尚未建立或隔离测试时用）。
fetch_hosts() {
  if [ -n "${RD_HOSTS_FILE:-}" ]; then grep -v '^[[:space:]]*#' "$RD_HOSTS_FILE" | grep -v '^[[:space:]]*$'; return 0; fi
  rd_ssh -n -o BatchMode=yes -o ConnectTimeout=15 "$DEV" 'cat ~/.config/remote-dev/hosts.conf 2>/dev/null' | LC_ALL=C tr -d '\r' | grep -v '^[[:space:]]*#' | grep -v '^[[:space:]]*$'
}

cmd_hosts() {
  local conf a addr user jump os note rc pending=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --alias) DEV="${2:-}"; shift 2;;
      --key) KEYFILE="${2:-}"; shift 2;;
      *) usage;;
    esac
  done
  ensure_key
  conf="$(fetch_hosts)"
  if [ -z "$conf" ]; then echo "开发机 $DEV 上没有 ~/.config/remote-dev/hosts.conf（或读不到），没有其余主机要配。"; return 0; fi
  while IFS='|' read -r a addr user jump os note; do
    [ -n "$a" ] || continue
    [ "$jump" = "@dev" ] && jump="$DEV"
    echo "-- ${a}（$os${note:+，$note}）"
    add_block "$a" "$addr" "$user" "$jump" || continue
    test_login "$a"; rc=$?
    if [ "$rc" = 10 ]; then pending="$pending $a"; fi
  done <<LINES
$conf
LINES
  if [ -n "$pending" ]; then
    echo
    echo "以下别名公钥未登记：$pending"
    echo "同一台机器的多个别名共用一份密钥文件，登记一次即可。经开发机转一道登记：$0 authorize <别名> --via $DEV"
  fi
}

# Windows 端追加公钥的 PowerShell 正文（变量 $k / $f / $admin 由调用处在前面拼上）。
ps_authorize_body() {
  cat <<'PS'
$ErrorActionPreference='Stop'
if (-not $f) { if ($admin) { $f = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys' } else { $f = Join-Path $env:USERPROFILE '.ssh\authorized_keys' } }
$d = Split-Path -Parent $f
if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
$new = -not (Test-Path $f)
if ($new) { New-Item -ItemType File -Path $f | Out-Null }
$raw = [IO.File]::ReadAllText($f)
if ($raw.Contains($k)) { 'RD_EXISTS' } else {
  $pre = ''
  if ($raw.Length -gt 0 -and -not $raw.EndsWith("`n")) { $pre = "`r`n" }
  [IO.File]::AppendAllText($f, $pre + $k + "`r`n", (New-Object Text.ASCIIEncoding))
  'RD_ADDED'
}
if ($new -and ($f -like '*administrators_authorized_keys')) { icacls $f /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null }
PS
}

cmd_authorize() {
  local target="" via="" direct=0 file="" row addr user os pub inner b64 ps out
  while [ $# -gt 0 ]; do
    case "$1" in
      --via) via="${2:-}"; shift 2;;
      --direct) direct=1; shift;;
      --alias) DEV="${2:-}"; shift 2;;
      --key) KEYFILE="${2:-}"; shift 2;;
      --file) file="${2:-}"; shift 2;;
      -*) usage;;
      *) if [ -z "$target" ]; then target="$1"; shift; else usage; fi;;
    esac
  done
  [ -n "$target" ] || usage
  if [ -z "$via" ] && [ "$direct" = 0 ]; then usage; fi
  [ -f "$KEYFILE.pub" ] || { echo "没有公钥 $KEYFILE.pub，先运行 $0 dev …" >&2; return 1; }
  pub="$(head -n 1 "$KEYFILE.pub")"
  case "$pub" in *"'"*) echo "公钥注释里有单引号，无法安全传递，请先改注释。" >&2; return 1;; esac

  row="$(fetch_hosts | awk -F'|' -v a="$target" '$1==a { print; exit }')"
  if [ -z "$row" ]; then
    echo "开发机 $DEV 的 hosts.conf 里没有 $target 这一行，不知道它的地址、账户和系统类型。" >&2
    echo "目标是 Linux 开发机本身时，用 ssh-copy-id 登记（见 $0 dev 的提示）。" >&2
    return 1
  fi
  IFS='|' read -r _a addr user _jump os _note <<LINES
$row
LINES

  case "$os" in
    linux)
      inner="umask 077; f='${file:-}'; [ -n \"\$f\" ] || f=\"\$HOME/.ssh/authorized_keys\"; mkdir -p \"\$(dirname \"\$f\")\"; touch \"\$f\"; k='$pub'; if grep -qxF \"\$k\" \"\$f\"; then echo RD_EXISTS; else [ -n \"\$(tail -c1 \"\$f\")\" ] && echo >> \"\$f\"; printf '%s\\n' \"\$k\" >> \"\$f\"; echo RD_ADDED; fi"
      b64="$(printf '%s' "$inner" | base64 | tr -d '\n')"
      REMOTE_CMD="echo $b64 | base64 -d | sh"
      ;;
    windows-admin|windows)
      ps="\$k='$pub'
\$f='${file:-}'
\$admin=\$$([ "$os" = windows-admin ] && echo true || echo false)
$(ps_authorize_body)"
      REMOTE_CMD="powershell -NoProfile -EncodedCommand $(rd_ps_b64 "$ps")"
      ;;
    *) echo "hosts.conf 里 $target 的系统类型是“${os}”，只支持 linux / windows-admin / windows。" >&2; return 1;;
  esac

  if [ "$direct" = 1 ]; then
    echo "直接连接 $target 登记公钥（提示输入密码时由用户输入）…"
    out="$(rd_ssh -o ConnectTimeout=20 "$target" "$REMOTE_CMD" | LC_ALL=C tr -d '\r')"
  else
    echo "经 $via 登记公钥到 $user@$addr …"
    out="$(rd_ssh -n -o BatchMode=yes -o ConnectTimeout=15 "$via" "ssh -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new $user@$addr '$REMOTE_CMD'" 2>&1 | LC_ALL=C tr -d '\r')"
  fi
  case "$out" in
    *RD_ADDED*) echo "已登记。";;
    *RD_EXISTS*) echo "对端已有这把公钥，没有重复追加。";;
    *) echo "登记失败：$out"; return 1;;
  esac
  if [ -z "$file" ]; then test_login "$target"; fi
}

cmd_pubkey() {
  while [ $# -gt 0 ]; do case "$1" in --key) KEYFILE="${2:-}"; shift 2;; *) usage;; esac; done
  [ -f "$KEYFILE.pub" ] || { echo "没有公钥 $KEYFILE.pub" >&2; return 1; }
  cat "$KEYFILE.pub"
}

[ $# -ge 1 ] || usage
SUB="$1"; shift
case "$SUB" in
  status) cmd_status "$@";;
  peers) cmd_peers "$@";;
  dev) cmd_dev "$@";;
  hosts) cmd_hosts "$@";;
  authorize) cmd_authorize "$@";;
  pubkey) cmd_pubkey "$@";;
  *) usage;;
esac
