#!/usr/bin/env bash
set -euo pipefail
umask 077
dir=/var/lib/mibebi-monitor
out="$dir/metrics.csv"
status="$dir/status"
mkdir -p "$dir"
chmod 700 "$dir"
mode="$1"
case "$mode" in
  install)
    hours="$2"
    [[ "$hours" =~ ^[0-9]+$ ]] && (( hours >= 24 )) || exit 2
    if [[ -f "$dir/started" ]]; then cat "$status"; exit 0; fi
    cat >/etc/systemd/system/mibebi-monitor.service <<'UNIT'
[Unit]
Description=Mibebi WAHA resource sample
After=docker.service
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/mibebi-monitor.sh sample
UNIT
    cat >/etc/systemd/system/mibebi-monitor.timer <<'UNIT'
[Unit]
Description=Sample Mibebi WAHA every five minutes
[Timer]
OnCalendar=*-*-* *:0/5:00
Persistent=true
AccuracySec=10s
Unit=mibebi-monitor.service
[Install]
WantedBy=timers.target
UNIT
    printf '%s\n' "$hours" >"$dir/hours"
    printf '%s\n' "$(date +%s)" >"$dir/started"
    printf '%s\n' 'epoch,timestamp,uptime_seconds,cpu_percent,memory_used_mb,memory_total_mb,swap_used_mb,disk_used_percent,container_cpu,container_memory,waha_health,health_latency_seconds,restarts,oom_killed,kernel_oom_events,container_id' >"$out"
    echo RUNNING >"$status"
    systemctl daemon-reload
    systemctl enable --now mibebi-monitor.timer
    systemctl start mibebi-monitor.service
    cat "$status"
    ;;
  status)
    if [[ -f "$status" ]]; then cat "$status"; else echo NOT_STARTED; fi
    ;;
  sample)
    exec 9>"$dir/monitor.lock"
    flock -n 9 || exit 0
    [[ -f "$dir/started" && -f "$dir/hours" && -f "$status" ]] || exit 2
    [[ "$(cat "$status")" == RUNNING ]] || exit 0
    ts="$(date -u --iso-8601=seconds)"
    epoch="$(date +%s)"
    up="$(awk '{print int($1)}' /proc/uptime)"
    mem_total="$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)"
    mem_avail="$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)"
    mem_used=$((mem_total-mem_avail))
    swap_used="$(awk '/SwapTotal/ {t=$2} /SwapFree/ {f=$2} END {print int((t-f)/1024)}' /proc/meminfo)"
    disk="$(df -P / | awk 'NR==2 {gsub("%","",$5);print $5}')"
    read -r idle total < <(awk '/^cpu / {idle=$5+$6; total=0; for(i=2;i<=9;i++)total+=$i; print idle,total}' /proc/stat)
    sleep 1
    read -r idle2 total2 < <(awk '/^cpu / {idle=$5+$6; total=0; for(i=2;i<=9;i++)total+=$i; print idle,total}' /proc/stat)
    cpu="$(awk -v a="$idle" -v b="$total" -v c="$idle2" -v d="$total2" 'BEGIN{if(d>b)printf "%.2f",100*(1-(c-a)/(d-b));else print 0}')"
    health=down; latency=NA
    if t="$(curl --fail --silent --max-time 8 -o /dev/null -w '%{time_total}' http://127.0.0.1:3000/health)"; then health=up;latency="$t";fi
    stats="$(docker stats --no-stream --format '{{.CPUPerc}},{{.MemUsage}}' waha 2>/dev/null || true)"
    container_cpu=NA;container_mem=NA
    if [[ "$stats" == *,* ]]; then container_cpu="$(printf '%s' "$stats" | cut -d, -f1)";container_mem="$(printf '%s' "$stats" | cut -d, -f2 | tr -d ' ')";fi
    restarts="$(docker inspect --format '{{.RestartCount}}' waha 2>/dev/null || echo NA)"
    oom="$(docker inspect --format '{{.State.OOMKilled}}' waha 2>/dev/null || echo NA)"
    cid="$(docker inspect --format '{{.Id}}' waha 2>/dev/null || echo NA)"
    kernel_oom="$(journalctl -k --since '5 minutes ago' --no-pager 2>/dev/null | grep -Eic 'out of memory|oom-kill|killed process' || true)"
    [[ "$kernel_oom" =~ ^[0-9]+$ ]] || kernel_oom=NA
    printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' "$epoch" "$ts" "$up" "$cpu" "$mem_used" "$mem_total" "$swap_used" "$disk" "$container_cpu" "$container_mem" "$health" "$latency" "$restarts" "$oom" "$kernel_oom" "$cid" >>"$out"
    hours="$(cat "$dir/hours")"
    start="$(cat "$dir/started")"
    if (( epoch-start >= hours*3600 )); then
      # Coverage is measured from actual records, not a process exit or wall clock alone.
      if awk -F, -v duration="$((hours*3600))" 'NR==2{first=$1;prev=$1;n=1;next} NR>2{if($1-prev>maxgap)maxgap=$1-prev;prev=$1;n++} END{exit !(n>=int(duration/300*0.95) && prev-first>=duration && maxgap<=900)}' "$out"; then
        echo COMPLETED >"$status"
        systemctl disable --now mibebi-monitor.timer
      elif (( epoch-start >= hours*3600+1800 )); then
        echo INCOMPLETE >"$status"
        systemctl disable --now mibebi-monitor.timer
      fi
    fi
    ;;
  *) echo 'Usage: monitor.sh install HOURS | status | sample' >&2;exit 2;;
esac
