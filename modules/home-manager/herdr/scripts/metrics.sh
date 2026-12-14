# herdr-metrics: one sample of this machine's CPU and memory, for the
# space-tree mod's machine headings (lib/metrics.js parses it). Installed on
# every herdr-core host, so the mod can run it on any machine it draws.
#
# Prints one line of nine space-separated integers or decimals, the same on
# Linux and macOS:
#
#   cpu_total cpu_idle ncpu mem_total mem_used swap_total swap_used load1 pressure
#
#   cpu_total  CPU time ticks since boot, all CPUs and states summed
#   cpu_idle   the idle part of cpu_total (Linux: idle + iowait)
#              Both are counters in the OS's own unit: only the difference
#              between two samples means anything. They may go backwards
#              (a reboot; on macOS a 32-bit counter wrapping).
#   ncpu       CPUs
#   mem_total  RAM, bytes
#   mem_used   RAM in use, bytes. Linux: MemTotal - MemAvailable. macOS:
#              app (anonymous - purgeable) + wired + compressed, Activity
#              Monitor's "Memory Used"
#   swap_total swap, bytes (0: no swap)
#   swap_used  swap in use, bytes
#   load1      the 1-minute load average
#   pressure   macOS's memory pressure level (1 normal, 2 warn, 4 critical);
#              0 on Linux, which reports none
#
# Exits non-zero, printing nothing, when a source can't be read.

case "$(uname -s)" in
  Linux)
    # Fields 2-9 of the cpu line only: guest and guest_nice are already
    # counted in user and nice.
    awk '
      FILENAME == "/proc/stat" && $1 == "cpu" { t = 0; for (i = 2; i <= 9 && i <= NF; i++) t += $i; idle = $5 + $6 }
      FILENAME == "/proc/stat" && $1 ~ /^cpu[0-9]/ { n++ }
      $1 == "MemTotal:" { mt = $2 } $1 == "MemAvailable:" { ma = $2 }
      $1 == "SwapTotal:" { st = $2 } $1 == "SwapFree:" { sf = $2 }
      FILENAME == "/proc/loadavg" { l = $1 }
      END {
        if (!t || !n || !mt || ma == "" || l == "") exit 1
        printf "%.0f %.0f %d %.0f %.0f %.0f %.0f %s 0\n", t, idle, n, mt * 1024, (mt - ma) * 1024, st * 1024, (st - sf) * 1024, l
      }' /proc/stat /proc/meminfo /proc/loadavg
    ;;
  Darwin)
    ticks=$(herdr-cpu-ticks)
    # Absolute paths: Nix's procps also ships a sysctl, and may come first on PATH.
    {
      /usr/sbin/sysctl hw.ncpu hw.memsize vm.loadavg vm.swapusage kern.memorystatus_vm_pressure_level
      /usr/bin/vm_stat
    } | awk -v ticks="$ticks" '
      # vm.swapusage prints sizes like 2048.00M.
      function bytes(s, n) {
        n = s + 0
        if (s ~ /K$/) return n * 1024
        if (s ~ /M$/) return n * 1048576
        if (s ~ /G$/) return n * 1073741824
        return n
      }
      $1 == "hw.ncpu:" { n = $2 }
      $1 == "hw.memsize:" { mt = $2 }
      $1 == "vm.loadavg:" { l = $3 }
      $1 == "vm.swapusage:" { st = bytes($4); su = bytes($7) }
      $1 == "kern.memorystatus_vm_pressure_level:" { p = $2 }
      /^Mach Virtual Memory Statistics:/ { match($0, /page size of [0-9]+/); ps = substr($0, RSTART + 13, RLENGTH - 13) }
      /^Pages wired down:/ { w = $NF + 0 }
      /^Pages purgeable:/ { pu = $NF + 0 }
      /^Anonymous pages:/ { a = $NF + 0 }
      /^Pages occupied by compressor:/ { c = $NF + 0 }
      END {
        split(ticks, tk, " ")
        if (!tk[1] || !n || !mt || !ps || a == "" || l == "" || p == "") exit 1
        printf "%.0f %.0f %d %.0f %.0f %.0f %.0f %s %d\n", tk[1], tk[2], n, mt, (a - pu + w + c) * ps, st, su, l, p
      }'
    ;;
  *)
    echo "herdr-metrics: unsupported OS $(uname -s)" >&2
    exit 1
    ;;
esac
