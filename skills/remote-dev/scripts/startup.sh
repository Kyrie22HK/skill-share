#!/usr/bin/env bash
# 按启动协议取回开发机上某个项目的入口文件、任务卡和仓库现状。只读，一次 ssh 往返。
# 用法：
#   startup.sh <口令词> [--alias <开发机别名>] [--out <本机保存目录>]
#   startup.sh --list   [--alias <开发机别名>]
# 口令词先查开发机上的档案 ~/.config/remote-dev/projects.tsv，查不到再按目录发现匹配。
# 退出码：0 成功；2 用法错误；3 口令词匹配不到或不唯一（已列出可选项目）；4 ssh 失败或输出不完整。
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/common.sh"

ALIAS="${REMOTE_DEV_ALIAS:-ubuntu}"
KEY=""; LIST=0; OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --alias) ALIAS="${2:?--alias 后面要跟别名}"; shift 2;;
    --out) OUT="${2:?--out 后面要跟目录}"; shift 2;;
    --list) LIST=1; shift;;
    -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0;;
    -*) echo "未知参数：$1" >&2; exit 2;;
    *) if [ -z "$KEY" ]; then KEY="$1"; else echo "只接受一个口令词" >&2; exit 2; fi; shift;;
  esac
done
if [ "$LIST" = 0 ] && [ -z "$KEY" ]; then sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; fi

TMPBASE="${TMPDIR:-/tmp}"; TMPBASE="${TMPBASE%/}"
WORK="$(mktemp -d "$TMPBASE/remote-dev.XXXXXX")" || exit 4
RAW="$WORK/raw.txt"

{
  printf 'RD_KEY_B64=%s\nRD_LIST=%s\n' "$(printf '%s' "$KEY" | base64 | tr -d '\n')" "$LIST"
  cat <<'REMOTE'
set -u
KEY="$(printf %s "${RD_KEY_B64:-}" | base64 -d 2>/dev/null || true)"
LIST="${RD_LIST:-0}"
PROFILE="$HOME/.config/remote-dev/projects.tsv"
ROOT="$HOME/Projects"
if [ -f "$PROFILE" ]; then
  r="$(sed -n 's/^@root|[[:space:]]*//p' "$PROFILE" | head -n 1 | sed 's/[[:space:]]*$//')"
  case "$r" in '') ;; '~'*) ROOT="$HOME${r#\~}";; *) ROOT="$r";; esac
fi
lower() { printf %s "$1" | tr '[:upper:]' '[:lower:]'; }
trim() { printf %s "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'; }
sec() { printf '\n@@RD_SECTION %s@@\n' "$1"; }

outer_repos() {
  local d out=""
  for d in "$ROOT/$1"/*/; do
    [ -e "${d}.git" ] && out="$out $(basename "$d")"
  done
  printf %s "${out# }"
}

# 每行：外层目录|工作区|入口|仓库
discover() {
  local ws w o e repos
  for ws in "$ROOT"/*/_ai_workspace/*/; do
    [ -d "$ws" ] || continue
    w="$(basename "$ws")"; o="$(basename "$(dirname "$(dirname "$ws")")")"
    if [ -f "${ws}AGENTS.md" ]; then e=AGENTS.md; elif [ -f "${ws}CLAUDE.md" ]; then e=CLAUDE.md; else continue; fi
    if [ -e "$ROOT/$o/$w/.git" ]; then repos="$w"; else repos="$(outer_repos "$o")"; fi
    printf '%s|%s|%s|%s\n' "$o" "$w" "$e" "$repos"
  done
}

# 每行：口令词|外层目录|工作区|入口|仓库|备注（已去首尾空白，跳过注释和 @ 行）
registered() {
  [ -f "$PROFILE" ] || return 0
  local keys outer wsname entry repos note
  while IFS='|' read -r keys outer wsname entry repos note || [ -n "$keys" ]; do
    keys="$(trim "$keys")"
    case "$keys" in ''|'#'*|'@'*) continue;; esac
    printf '%s|%s|%s|%s|%s|%s\n' "$keys" "$(trim "$outer")" "$(trim "$wsname")" "$(trim "$entry")" "$(trim "$repos")" "$(trim "$note")"
  done < "$PROFILE"
}

print_list() {
  local reg disc o w e rp
  reg="$(registered)"; disc="$(discover)"
  echo "项目根：$ROOT"
  if [ -f "$PROFILE" ]; then echo "档案：$PROFILE"; else echo "档案：未建立（$PROFILE 不存在），以下全部来自目录发现"; fi
  echo
  echo "口令词 | 外层目录 | 工作区 | 入口 | 仓库 | 备注 | 来源"
  [ -n "$reg" ] && printf '%s\n' "$reg" | sed 's/$/|档案/; s/|/ | /g'
  printf '%s\n' "$disc" | while IFS='|' read -r o w e rp; do
    [ -n "$o" ] || continue
    if [ -n "$reg" ] && printf '%s\n' "$reg" | awk -F'|' -v o="$o" -v w="$w" '$2==o && $3==w { f=1 } END { exit f?0:1 }'; then continue; fi
    printf '%s | %s | %s | %s | %s |  | 目录发现（未登记）\n' "$w" "$o" "$w" "$e" "$rp"
  done
}

if [ "$LIST" = 1 ]; then sec list; print_list; sec end; exit 0; fi

want="$(lower "$KEY")"
hit=""; n=0; src=""
reg="$(registered)"
if [ -n "$reg" ]; then
  oldifs="$IFS"
  while IFS='|' read -r keys outer wsname entry repos note; do
    set -f; IFS=','
    for k in $keys; do
      IFS="$oldifs"
      if [ "$(lower "$(trim "$k")")" = "$want" ]; then hit="$outer|$wsname|$entry|$repos|$note"; n=$((n+1)); break; fi
    done
    set +f; IFS="$oldifs"
  done <<LINES
$reg
LINES
  src="档案 $PROFILE"
fi

if [ "$n" -eq 0 ]; then
  disc="$(discover)"
  cand="$(printf '%s\n' "$disc" | awk -F'|' -v k="$want" 'tolower($2)==k')"
  [ -n "$cand" ] || cand="$(printf '%s\n' "$disc" | awk -F'|' -v k="$want" 'tolower($1)==k')"
  [ -n "$cand" ] || cand="$(printf '%s\n' "$disc" | awk -F'|' -v k="$want" 'k!="" && index(tolower($2),k)>0')"
  n="$(printf '%s' "$cand" | grep -c . || true)"
  if [ "$n" -eq 1 ]; then hit="$cand|"; src="目录发现（档案里没有登记这个口令词）"; fi
fi

if [ "$n" -ne 1 ]; then
  sec unresolved
  if [ "$n" -eq 0 ]; then echo "口令词“${KEY}”没有匹配到任何项目。"; else echo "口令词“${KEY}”匹配到 $n 个项目，无法确定是哪一个。"; fi
  echo "可选项目如下。向用户确认后，用其中一个口令词或工作区名重试："
  echo
  print_list
  sec end
  exit 3
fi

IFS='|' read -r outer wsname entry repos note <<LINES
$hit
LINES
wsdir="$ROOT/$outer/_ai_workspace/$wsname"
if [ -z "$entry" ]; then
  if [ -f "$wsdir/AGENTS.md" ]; then entry=AGENTS.md; else entry=CLAUDE.md; fi
fi
sec resolve
echo "口令词：$KEY"
echo "来源：$src"
echo "开发机：$(hostname)（账户 $(whoami)）"
echo "外层目录：$ROOT/$outer"
echo "工作区：$wsdir"
echo "入口文件：$wsdir/$entry$([ -f "$wsdir/$entry" ] || echo '  【不存在】')"
echo "任务卡：$wsdir/current_task.md$([ -f "$wsdir/current_task.md" ] || echo '  【不存在】')"
echo "仓库：${repos:-（未登记，也没有发现）}"
[ -n "$note" ] && echo "备注：$note"
echo "工作区内的文件：$(ls "$wsdir" 2>/dev/null | tr '\n' ' ')"
sec git
echo "以下命令都从外层目录 $ROOT/$outer 执行。"
echo
for rp in $repos; do
  echo "## $rp"
  if [ ! -e "$ROOT/$outer/$rp/.git" ]; then echo "（$ROOT/$outer/$rp 不是 git 仓库）"; echo; continue; fi
  echo "\$ git --no-optional-locks -C $rp status --short --branch"
  st="$(cd "$ROOT/$outer" && git --no-optional-locks -C "$rp" status --short --branch 2>&1 </dev/null)"
  total="$(printf '%s\n' "$st" | wc -l | tr -d ' ')"
  printf '%s\n' "$st" | head -n 41
  if [ "$total" -gt 41 ]; then echo "…（工作树共 $((total-1)) 项改动，这里只显示前 40 项）"; fi
  echo "\$ git --no-optional-locks -C $rp log -1"
  (cd "$ROOT/$outer" && git --no-optional-locks -C "$rp" log -1 --format='%h  %ad  %an%n%s' --date=format:'%Y-%m-%d %H:%M' 2>&1 </dev/null)
  echo
done
sec entry
cat "$wsdir/$entry" 2>/dev/null </dev/null
sec task
cat "$wsdir/current_task.md" 2>/dev/null </dev/null
sec end
REMOTE
} | rd_ssh -o BatchMode=yes -o ConnectTimeout=15 "$ALIAS" 'bash -s' > "$RAW"
rc=$?

if [ ! -s "$RAW" ] || ! grep -q '^@@RD_SECTION end@@$' "$RAW"; then
  echo "ssh $ALIAS 失败或输出不完整（退出码 ${rc}）。运行 $HERE/check.sh $ALIAS 判断卡在哪一层。" >&2
  [ -s "$RAW" ] && head -n 20 "$RAW" >&2
  rm -rf "$WORK"
  exit 4
fi

awk -v out="$WORK" '
  /^@@RD_SECTION [a-z]+@@$/ { name=$2; sub(/@@$/, "", name); f=out "/" name ".txt"; printf "" > f; next }
  f != "" { print > f }
' "$RAW"
# 每段末尾有一行分隔用的空行，去掉
for f in "$WORK"/*.txt; do
  [ "$f" = "$RAW" ] && continue
  if [ -s "$f" ] && [ -z "$(tail -n 1 "$f")" ]; then sed '$d' "$f" > "$f.tmp" && mv "$f.tmp" "$f"; fi
done

if [ -f "$WORK/list.txt" ]; then cat "$WORK/list.txt"; rm -rf "$WORK"; exit 0; fi
if [ -f "$WORK/unresolved.txt" ]; then cat "$WORK/unresolved.txt"; rm -rf "$WORK"; exit 3; fi

if [ -z "$OUT" ]; then
  ws="$(sed -n 's/^工作区：.*\///p' "$WORK/resolve.txt" | head -n 1 | tr -c 'A-Za-z0-9._\n-' '_')"
  [ -n "$ws" ] || ws="project"
  OUT="$TMPBASE/remote-dev-startup/$ws"
fi
mkdir -p "$OUT" || exit 4
mv "$WORK/resolve.txt" "$OUT/resolve.txt"
mv "$WORK/git.txt" "$OUT/git.txt"
mv "$WORK/entry.txt" "$OUT/entry.md"
mv "$WORK/task.txt" "$OUT/current_task.md"
rm -rf "$WORK"

cat "$OUT/resolve.txt"
echo
echo "---- 仓库现状 ----"
cat "$OUT/git.txt"
echo "---- 全文已保存到本机（逐个读完再写简报）----"
for f in entry.md current_task.md; do
  printf '%s  （%s 字节）\n' "$OUT/$f" "$(wc -c < "$OUT/$f" | tr -d ' ')"
done
echo "取回时间：$(date '+%Y-%m-%d %H:%M:%S')"
