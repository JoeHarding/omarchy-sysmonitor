#!/bin/sh
# Fast, dependency-free telemetry collector for the jwh.sysmonitor Omarchy plugin.
# Usage: collect.sh [light|full]
MODE="${1:-light}"

# Uptime (monotonic timestamp for exact rate deltas + uptime display)
read -r UP_SEC _ < /proc/uptime 2>/dev/null
printf 'uptime\t%s\n' "${UP_SEC:-0}"

# CPU jiffies (/proc/stat) + Memory (/proc/meminfo) + Load (/proc/loadavg) in one awk pass
LC_ALL=C awk -v full="$MODE" '
  FILENAME == "/proc/stat" {
    if ($1 == "cpu") {
      idle = $5 + $6
      total = 0
      for (i = 2; i <= NF; i++) total += $i
      printf "cpu_tot\t%.0f\t%.0f\n", idle, total
    } else if (full == "full" && $1 ~ /^cpu[0-9]+$/) {
      idx = substr($1, 4)
      idle = $5 + $6
      total = 0
      for (i = 2; i <= NF; i++) total += $i
      printf "cpu_core\t%s\t%.0f\t%.0f\n", idx, idle, total
    }
    next
  }
  FILENAME == "/proc/meminfo" {
    if ($1 == "MemTotal:") mem_tot = $2
    else if ($1 == "MemAvailable:") mem_avail = $2
    else if ($1 == "Cached:") mem_cached = $2
    else if ($1 == "Buffers:") mem_buf = $2
    else if ($1 == "SReclaimable:") mem_srec = $2
    else if ($1 == "SwapTotal:") swap_tot = $2
    else if ($1 == "SwapFree:") swap_free = $2
    next
  }
  FILENAME == "/proc/loadavg" {
    printf "load\t%s\t%s\t%s\t%s\n", $1, $2, $3, $4
    nextfile
  }
  END {
    printf "mem\t%.0f\t%.0f\t%.0f\t%.0f\t%.0f\n", mem_tot + 0, mem_avail + 0, (mem_cached + mem_buf + mem_srec) + 0, swap_tot + 0, swap_free + 0
  }
' /proc/stat /proc/meminfo /proc/loadavg 2>/dev/null

# Hardware sensors via hwmon (resilient to hwmon renumbering)
FAN_RPM=""
for d in /sys/class/hwmon/hwmon*; do
  [ -r "$d/name" ] || continue
  read -r n < "$d/name" 2>/dev/null
  case "$n" in
    k10temp|coretemp|zenpower|zenpower3)
      if [ -r "$d/temp1_input" ]; then
        read -r v < "$d/temp1_input" 2>/dev/null
        [ -n "$v" ] && printf 'hw\tcpu_temp\t%s\n' "$v"
      fi
      ;;
    amdgpu|nouveau|radeon)
      if [ -r "$d/temp1_input" ]; then
        read -r v < "$d/temp1_input" 2>/dev/null
        [ -n "$v" ] && printf 'hw\tgpu_temp\t%s\n' "$v"
      fi
      if [ -r "$d/power1_average" ]; then
        read -r v < "$d/power1_average" 2>/dev/null
        [ -n "$v" ] && printf 'hw\tgpu_power\t%s\n' "$v"
      elif [ -r "$d/power1_input" ]; then
        read -r v < "$d/power1_input" 2>/dev/null
        [ -n "$v" ] && printf 'hw\tgpu_power\t%s\n' "$v"
      fi
      if [ -r "$d/freq1_input" ]; then
        read -r v < "$d/freq1_input" 2>/dev/null
        [ -n "$v" ] && printf 'hw\tgpu_freq\t%s\n' "$v"
      fi
      ;;
    nvme)
      if [ -r "$d/temp1_input" ]; then
        read -r v < "$d/temp1_input" 2>/dev/null
        [ -n "$v" ] && printf 'hw\tnvme_temp\t%s\n' "$v"
      fi
      ;;
    spd5118|jc42)
      if [ -r "$d/temp1_input" ]; then
        read -r v < "$d/temp1_input" 2>/dev/null
        [ -n "$v" ] && printf 'hw\tram_temp\t%s\n' "$v"
      fi
      ;;
    ath11k_hwmon|iwlwifi_1|mt7921_phy0|rtw89*)
      if [ -r "$d/temp1_input" ]; then
        read -r v < "$d/temp1_input" 2>/dev/null
        [ -n "$v" ] && printf 'hw\twifi_temp\t%s\n' "$v"
      fi
      ;;
    thinkpad|dell_smm|asus-ec-sensors|nct*|it87*|corsaircpro)
      if [ -r "$d/fan1_input" ]; then
        read -r v < "$d/fan1_input" 2>/dev/null
        if [ -n "$v" ] && { [ -z "$FAN_RPM" ] || [ "$v" -gt 0 ] 2>/dev/null; }; then
          FAN_RPM="$v"
        fi
      fi
      ;;
  esac
done
[ -n "$FAN_RPM" ] && printf 'hw\tfan_rpm\t%s\n' "$FAN_RPM"

# GPU busy %, dedicated VRAM, and shared GTT memory (AMD/DRM sysfs)
for card in /sys/class/drm/card[0-9]/device; do
  if [ -r "$card/gpu_busy_percent" ]; then
    read -r busy < "$card/gpu_busy_percent" 2>/dev/null
    vused=0
    vtot=0
    gused=0
    gtot=0
    [ -r "$card/mem_info_vram_used" ] && read -r vused < "$card/mem_info_vram_used" 2>/dev/null
    [ -r "$card/mem_info_vram_total" ] && read -r vtot < "$card/mem_info_vram_total" 2>/dev/null
    [ -r "$card/mem_info_gtt_used" ] && read -r gused < "$card/mem_info_gtt_used" 2>/dev/null
    [ -r "$card/mem_info_gtt_total" ] && read -r gtot < "$card/mem_info_gtt_total" 2>/dev/null
    printf 'gpu\t%s\t%s\t%s\t%s\t%s\n' "${busy:-0}" "${vused:-0}" "${vtot:-0}" "${gused:-0}" "${gtot:-0}"
    break
  fi
done

if [ "$MODE" = "full" ]; then
  # CPU model (short)
  LC_ALL=C awk -F: '/^model name/ { gsub(/^[ \t]+|[ \t]+$/, "", $2); print "cpu_model\t" $2; exit }' /proc/cpuinfo 2>/dev/null

  # CPU frequencies & governor
  LC_ALL=C awk '
    BEGIN { sum = 0; n = 0; maxf = 0 }
    {
      v = $1 + 0
      if (v > 0) {
        sum += v
        n++
        if (v > maxf) maxf = v
      }
    }
    END {
      if (n > 0) printf "cpu_freq\t%.0f\t%.0f\n", sum / n, maxf
    }
  ' /sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq 2>/dev/null

  if [ -r /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor ]; then
    read -r gov < /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null
    [ -n "$gov" ] && printf 'cpu_gov\t%s\n' "$gov"
  fi

  # Root filesystem usage
  LC_ALL=C df -kP / 2>/dev/null | awk 'NR==2 { printf "disk_df\t%s\t%s\t%s\n", $5, $3, $2 }'

  # Physical disk I/O sectors (512B sectors read / written)
  LC_ALL=C awk '
    $3 ~ /^(nvme[0-9]+n[0-9]+|sd[a-z]+|vd[a-z]+|mmcblk[0-9]+)$/ {
      r += $6
      w += $10
    }
    END { printf "disk_io\t%.0f\t%.0f\n", r + 0, w + 0 }
  ' /proc/diskstats 2>/dev/null

  # Active network interface bytes
  LC_ALL=C awk '
    NR > 2 {
      iface = $1
      sub(/:$/, "", iface)
      if (iface == "lo" || iface ~ /^(docker|br-|veth|virbr|tailscale|wg|tun|tap)/) next
      rx = $2 + 0
      tx = $10 + 0
      tot = rx + tx
      if (tot >= best_tot) {
        best_tot = tot
        best_if = iface
        best_rx = rx
        best_tx = tx
      }
    }
    END {
      if (best_if != "") printf "net\t%s\t%.0f\t%.0f\n", best_if, best_rx, best_tx
    }
  ' /proc/net/dev 2>/dev/null

  # Top 8 processes by CPU and top 8 by RAM (comm only, excluding our own ps/awk collector)
  LC_ALL=C ps -eo pid=,%cpu=,%mem=,rss=,comm= --sort=-%cpu 2>/dev/null | awk '
    {
      pid = $1; pcpu = $2; pmem = $3; rss = $4
      $1 = $2 = $3 = $4 = ""
      sub(/^[ \t]+/, "")
      gsub(/\t/, " ")
      if ($0 == "ps" || $0 == "awk" || $0 == "collect.sh") next
      count++
      if (count <= 8) printf "proc_cpu\t%s\t%s\t%s\t%s\t%s\n", pid, pcpu, pmem, rss, $0
    }
  '
  LC_ALL=C ps -eo pid=,%cpu=,%mem=,rss=,comm= --sort=-rss 2>/dev/null | awk '
    {
      pid = $1; pcpu = $2; pmem = $3; rss = $4
      $1 = $2 = $3 = $4 = ""
      sub(/^[ \t]+/, "")
      gsub(/\t/, " ")
      if ($0 == "ps" || $0 == "awk" || $0 == "collect.sh") next
      count++
      if (count <= 8) printf "proc_mem\t%s\t%s\t%s\t%s\t%s\n", pid, pcpu, pmem, rss, $0
    }
  '
fi
