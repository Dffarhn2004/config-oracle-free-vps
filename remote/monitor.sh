#!/usr/bin/env bash
set -euo pipefail
duration_hours="${1:-24}"
interval_seconds="${2:-300}"
if [[ ! "$duration_hours" =~ ^[1-9][0-9]*$ || ! "$interval_seconds" =~ ^[1-9][0-9]*$ ]]; then echo 'Invalid monitoring duration or interval.' >&2; exit 2; fi
out="/var/log/mibebi-monitor.csv"
mkdir -p "$(dirname "$out")"
if [[ ! -f "$out" ]]; then echo 'timestamp,uptime_seconds,cpu_percent,memory_used_mb,memory_total_mb,swap_used_mb,disk_used_percent,waha_health,restarts' >"$out"; fi
end=$((SECONDS + duration_hours*3600))
while (( SECONDS < end )); do
  ts="$(date --iso-8601=seconds)"
  up="$(awk '{print int($1)}' /proc/uptime)"
  mem_total="$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)"
  mem_avail="$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)"
  mem_used=$((mem_total-mem_avail))
  swap_used="$(awk '/SwapTotal/ {t=$2} /SwapFree/ {f=$2} END {print int((t-f)/1024)}' /proc/meminfo)"
  disk="$(df -P / | awk 'NR==2 {gsub("%","",$5);print $5}')"
  read -r cpu_idle cpu_total < <(awk '/^cpu / {idle=$5+$6; total=0; for(i=2;i<=NF;i++) total+=$i; print idle,total}' /proc/stat)
  sleep 1
  read -r cpu_idle2 cpu_total2 < <(awk '/^cpu / {idle=$5+$6; total=0; for(i=2;i<=NF;i++) total+=$i; print idle,total}' /proc/stat)
  cpu="$(awk -v i1="$cpu_idle" -v t1="$cpu_total" -v i2="$cpu_idle2" -v t2="$cpu_total2" 'BEGIN {if(t2==t1) print 0; else printf "%.2f",100*(1-(i2-i1)/(t2-t1))}')"
  health='down'; curl --fail --silent --max-time 8 http://127.0.0.1:3000/health >/dev/null && health='up' || true
  restarts="$(docker inspect --format '{{.RestartCount}}' waha 2>/dev/null || echo 0)"
  echo "$ts,$up,$cpu,$mem_used,$mem_total,$swap_used,$disk,$health,$restarts" >>"$out"
  sleep "$interval_seconds"
done
echo "Monitoring complete: $out"
