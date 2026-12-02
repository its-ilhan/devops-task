#!/usr/bin/env bash
#
# system_health.sh - collect basic host health metrics.
#
# Exit codes:  0 = healthy, 1 = warning, 2 = critical
# A metric is WARNING at >= its threshold and CRITICAL at >= threshold + 10
# (capped at 100), so monitoring tools can tell "getting full" from "on fire".

set -euo pipefail

# ---- defaults ---------------------------------------------------------------
CPU_THRESHOLD=90
MEM_THRESHOLD=85
DISK_THRESHOLD=80
LOG_FILE="./health_log.txt"
MAX_LOG_KB=1024     # rotate when the log is bigger than this
KEEP_LOGS=5         # how many rotated files to keep
JSON_OUTPUT=0

usage() {
  cat <<'EOF'
Usage: system_health.sh [options]

Options:
  --cpu N       CPU usage warning threshold in percent   (default 90)
  --mem N       Memory usage warning threshold in percent (default 85)
  --disk N      Disk usage warning threshold in percent   (default 80)
  --log FILE    Log file to append to                    (default ./health_log.txt)
  --json        Print and log one JSON object per run instead of text
  -h, --help    Show this help

Alerts: set ALERT_WEBHOOK_URL to a Slack/Discord-compatible webhook and a
message is posted whenever the result is warning or critical.

Exit codes: 0 healthy, 1 warning, 2 critical.
Critical is the warning threshold + 10 points (max 100).
EOF
}

die() {
  echo "error: $*" >&2
  exit 3
}

is_number() {
  [[ "$1" =~ ^[0-9]+$ ]] && (("$1" >= 1 && "$1" <= 100))
}

# ---- argument parsing -------------------------------------------------------
while (($# > 0)); do
  case "$1" in
    --cpu | --mem | --disk | --log)
      (($# >= 2)) || die "$1 needs a value"
      case "$1" in
        --cpu) is_number "$2" || die "--cpu must be 1-100"; CPU_THRESHOLD=$2 ;;
        --mem) is_number "$2" || die "--mem must be 1-100"; MEM_THRESHOLD=$2 ;;
        --disk) is_number "$2" || die "--disk must be 1-100"; DISK_THRESHOLD=$2 ;;
        --log) LOG_FILE=$2 ;;
      esac
      shift 2
      ;;
    --json)
      JSON_OUTPUT=1
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      die "unknown option: $1"
      ;;
  esac
done

# ---- collectors -------------------------------------------------------------
cpu_usage() {
  # Sample /proc/stat twice, one second apart, and compute busy %.
  local _ u1 n1 s1 i1 w1 q1 sq1 u2 n2 s2 i2 w2 q2 sq2
  read -r _ u1 n1 s1 i1 w1 q1 sq1 _ < /proc/stat
  sleep 1
  read -r _ u2 n2 s2 i2 w2 q2 sq2 _ < /proc/stat
  local idle1=$((i1 + w1)) idle2=$((i2 + w2))
  local total1=$((u1 + n1 + s1 + i1 + w1 + q1 + sq1))
  local total2=$((u2 + n2 + s2 + i2 + w2 + q2 + sq2))
  local dt=$((total2 - total1)) di=$((idle2 - idle1))
  if ((dt <= 0)); then
    echo 0
  else
    echo $(((100 * (dt - di)) / dt))
  fi
}

mem_usage() {
  local total avail
  total=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)
  avail=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
  echo $(((100 * (total - avail)) / total))
}

json_escape() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  printf '%s' "$s"
}

# ---- severity tracking ------------------------------------------------------
EXIT_CODE=0
WARNINGS=()

check() {
  # check <label> <value> <warn-threshold>
  local label=$1 value=$2 warn=$3
  local crit=$((warn + 10))
  ((crit > 100)) && crit=100
  if ((value >= crit)); then
    WARNINGS+=("[CRITICAL] $label at ${value}% (critical >= ${crit}%)")
    EXIT_CODE=2
  elif ((value >= warn)); then
    WARNINGS+=("[WARNING] $label at ${value}% (threshold ${warn}%)")
    ((EXIT_CODE < 1)) && EXIT_CODE=1
  fi
  return 0
}

# ---- log rotation -----------------------------------------------------------
rotate_log() {
  [[ -f "$LOG_FILE" ]] || return 0
  local size_kb
  size_kb=$(($(wc -c < "$LOG_FILE") / 1024))
  ((size_kb >= MAX_LOG_KB)) || return 0
  local i
  for ((i = KEEP_LOGS - 1; i >= 1; i--)); do
    [[ -f "$LOG_FILE.$i" ]] && mv -f "$LOG_FILE.$i" "$LOG_FILE.$((i + 1))"
  done
  mv -f "$LOG_FILE" "$LOG_FILE.1"
  rm -f "$LOG_FILE.$((KEEP_LOGS + 1))"
}

# ---- collect ----------------------------------------------------------------
TIMESTAMP=$(date -u +%Y-%m-%dT%H:%M:%SZ)
HOST=$(hostname)

CPU=$(cpu_usage)
MEM=$(mem_usage)
read -r LOAD1 LOAD5 LOAD15 _ < /proc/loadavg
CORES=$(nproc)

check "CPU usage" "$CPU" "$CPU_THRESHOLD"
check "Memory usage" "$MEM" "$MEM_THRESHOLD"

DISK_NAMES=()
DISK_PCTS=()
while read -r fs pct mount; do
  pct=${pct%\%}
  DISK_NAMES+=("$mount ($fs)")
  DISK_PCTS+=("$pct")
  check "Disk $mount" "$pct" "$DISK_THRESHOLD"
done < <(df -P -x tmpfs -x devtmpfs -x squashfs -x overlay 2> /dev/null | awk 'NR>1 {print $1, $5, $6}')

# Load average above the core count means processes are queueing for CPU.
if awk -v l="$LOAD1" -v c="$CORES" 'BEGIN {exit !(l > c)}'; then
  WARNINGS+=("[WARNING] Load average ${LOAD1} exceeds core count ${CORES}")
  ((EXIT_CODE < 1)) && EXIT_CODE=1
fi

TOP_PROCS=()
while read -r pid mempct comm; do
  TOP_PROCS+=("$pid|$mempct|$comm")
done < <(ps -eo pid=,%mem=,comm= --sort=-%mem | sed -n '1,5p')

# ---- output -----------------------------------------------------------------
case $EXIT_CODE in
  0) STATUS=healthy ;;
  1) STATUS=warning ;;
  *) STATUS=critical ;;
esac

render_text() {
  echo "[$TIMESTAMP] host=$HOST status=$STATUS"
  echo "  cpu=${CPU}% mem=${MEM}% load=${LOAD1} ${LOAD5} ${LOAD15} (cores=${CORES})"
  local i
  for i in "${!DISK_NAMES[@]}"; do
    echo "  disk ${DISK_NAMES[$i]}: ${DISK_PCTS[$i]}%"
  done
  echo "  top 5 processes by memory:"
  local entry pid mempct comm
  for entry in "${TOP_PROCS[@]}"; do
    IFS='|' read -r pid mempct comm <<< "$entry"
    echo "    pid=$pid mem=${mempct}% cmd=$comm"
  done
  for i in "${WARNINGS[@]+"${WARNINGS[@]}"}"; do
    echo "$i"
  done
}

render_json() {
  local disks="" procs="" warns="" i entry pid mempct comm
  for i in "${!DISK_NAMES[@]}"; do
    disks+="${disks:+,}{\"mount\":\"$(json_escape "${DISK_NAMES[$i]}")\",\"used_percent\":${DISK_PCTS[$i]}}"
  done
  for entry in "${TOP_PROCS[@]}"; do
    IFS='|' read -r pid mempct comm <<< "$entry"
    procs+="${procs:+,}{\"pid\":$pid,\"mem_percent\":$mempct,\"command\":\"$(json_escape "$comm")\"}"
  done
  for i in "${WARNINGS[@]+"${WARNINGS[@]}"}"; do
    warns+="${warns:+,}\"$(json_escape "$i")\""
  done
  printf '{"timestamp":"%s","host":"%s","status":"%s","exit_code":%d,' \
    "$TIMESTAMP" "$(json_escape "$HOST")" "$STATUS" "$EXIT_CODE"
  printf '"cpu_percent":%s,"mem_percent":%s,' "$CPU" "$MEM"
  printf '"load":{"1m":%s,"5m":%s,"15m":%s,"cores":%s},' "$LOAD1" "$LOAD5" "$LOAD15" "$CORES"
  printf '"disks":[%s],"top_processes":[%s],"warnings":[%s]}\n' "$disks" "$procs" "$warns"
}

if ((JSON_OUTPUT == 1)); then
  OUTPUT=$(render_json)
else
  OUTPUT=$(render_text)
fi

echo "$OUTPUT"

rotate_log
echo "$OUTPUT" >> "$LOG_FILE"

# Optional: notify a webhook (URL comes from the environment, never hardcoded)
if ((EXIT_CODE > 0)) && [[ -n "${ALERT_WEBHOOK_URL:-}" ]]; then
  msg="$HOST health $STATUS: ${WARNINGS[*]}"
  # Slack uses "text", Discord uses "content": send both so either works.
  curl -fsS -m 10 -X POST -H 'Content-Type: application/json' \
    -d "{\"text\":\"$(json_escape "$msg")\",\"content\":\"$(json_escape "$msg")\"}" \
    "$ALERT_WEBHOOK_URL" > /dev/null || echo "warning: webhook delivery failed" >&2
fi

exit "$EXIT_CODE"
