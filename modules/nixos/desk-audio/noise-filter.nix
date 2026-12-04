{
  config,
  lib,
  pkgs,
  ...
}:
# DeepFilterNet in front of one microphone, as a WirePlumber smart filter
# targeting that microphone by node name.
#
# maicord has no noise suppression of its own on Linux and leaves it to the
# audio server. A smart filter with a target sits in front of that source
# (filter.smart in WirePlumber's docs, policies/smart_filters): a program
# recording from it, by default or by name, is linked to this filter's output
# and the filter to the real input, while programs on other inputs stay raw.
# On Apple silicon it can target Asahi's microphone chain, whose output is an
# ordinary source, and then sits after it.
#
# The filter runs in its own `pipewire -c` process, the user unit
# desk-noise-filter, not in the session daemon: the plugin's run() blocks
# until its worker thread has produced output, and one process holds only one
# chain (several serialize and drop cycles). The desk's helper
# (desk-noise-filter, modules/home-manager/desk) picks the microphone: it
# writes $XDG_RUNTIME_DIR/desk/noise-filter.json and restarts the unit to move
# the filter, or removes it and stops the unit to switch it off. The unit
# makes its conf from that file at every start (noise-filter-conf.nix) and
# does not start without one, so the filter is off after every boot.
{
  config = lib.mkIf config.custom.desk.audio.noiseFilter {
    systemd.user.services.desk-noise-filter =
      let
        conf = lib.getExe (pkgs.callPackage ./noise-filter-conf.nix { });
        state = "%t/desk/noise-filter.json";
      in
      {
        description = "DeepFilterNet noise filter in front of one microphone";
        # A filter process outlives the session daemon it was a client of,
        # with its module unloaded, so it stops and starts with the daemon.
        wantedBy = [ "pipewire.service" ];
        bindsTo = [ "pipewire.service" ];
        after = [ "pipewire.service" ];
        # Starved of CPU, the plugin aborts about every 30 s once it has
        # fallen a second behind; this ends that loop with the microphone
        # unfiltered. Every start counts, so the desk resets the counter
        # (reset-failed) before it starts or moves the filter.
        startLimitIntervalSec = 600;
        startLimitBurst = 5;
        serviceConfig = {
          ExecCondition = "${conf} check ${state}";
          ExecStartPre = "${conf} write ${state} %t/desk-noise-filter/desk-noise-filter.conf";
          ExecStart = "${lib.getExe' config.services.pipewire.package "pipewire"} -c %t/desk-noise-filter/desk-noise-filter.conf";
          RuntimeDirectory = "desk-noise-filter";
          Environment = "RUST_LOG_STYLE=SYSTEMD";
          Restart = "on-failure";
          RestartSec = 1;
          # While a core is written, the dead process's nodes stay in the
          # graph and programs recording through the filter get nothing.
          LimitCORE = 0;
        };
      };
  };
}
