// herdr-cpu-ticks: macOS's CPU time since boot, as "<total> <idle>" ticks
// summed over all CPUs, for herdr-metrics. macOS has no command that prints
// these counters, and a CPU % needs two of them to take the difference.
// Each state's counter is 32 bits and can wrap on a long uptime; the reader
// takes a sample that went backwards as a fresh start.
#include <mach/mach.h>
#include <stdio.h>

int main(void) {
  host_cpu_load_info_data_t info;
  mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
  if (host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, (host_info_t)&info, &count) != KERN_SUCCESS) {
    fprintf(stderr, "herdr-cpu-ticks: host_statistics failed\n");
    return 1;
  }
  unsigned long long total = 0;
  for (int i = 0; i < CPU_STATE_MAX; i++) total += info.cpu_ticks[i];
  printf("%llu %llu\n", total, (unsigned long long)info.cpu_ticks[CPU_STATE_IDLE]);
  return 0;
}
