# NightSprings-NixOS' battery charge limit and power presets.
#
# On battery, the PPD profile picks a preset: power-saver is Efficient,
# balanced is Balanced, performance is Performance. On AC the Mac is a
# desktop whatever the profile: no CPU budget, no sleep, the lid ignored.
#
# UPower is the only writer of macsmc-battery's charge_control_* attributes:
# anything else writing them leaves UPower's ChargeThresholdEnabled stale
# until upowerd restarts.
{
  config,
  pkgs,
  ...
}:
let
  upowerBattery = "/org/freedesktop/UPower/devices/battery_macsmc_battery";
in
{
  # UPower re-applies the limit when the battery appears only if this file
  # holds exactly "1", with no newline. Writing it before every start makes a
  # boot or a upowerd restart come back at 80%, ending a one-shot top-up.
  # It runs in upowerd's own sandbox, where /var/lib/upower is writable.
  systemd.services.upower.serviceConfig.ExecStartPre =
    "${pkgs.runtimeShell} -c 'printf 1 > /var/lib/upower/charging-threshold-status'";

  # UPower takes the limit (start,end) from this udev property, which its
  # 60-upower-battery hwdb also sets today. The firmware fixes start at end - 5.
  # extraRules land in 99-local.rules, after UPower's rules, so this wins.
  services.udev.extraRules = ''
    SUBSYSTEM=="power_supply", KERNEL=="macsmc-battery", ACTION!="remove", ENV{CHARGE_LIMIT}="75,80"
    SUBSYSTEM=="power_supply", KERNEL=="macsmc-battery", ACTION=="change", ATTR{status}=="Full", RUN+="${config.systemd.package}/bin/systemctl --no-block start charge-limit-rearm.service"
    SUBSYSTEM=="power_supply", KERNEL=="macsmc-battery", ACTION=="change", ATTR{capacity}=="100", RUN+="${config.systemd.package}/bin/systemctl --no-block start charge-limit-rearm.service"
    SUBSYSTEM=="power_supply", KERNEL=="macsmc-ac", ACTION=="change", ATTR{online}=="0", RUN+="${config.systemd.package}/bin/systemctl --no-block start charge-limit-rearm.service"

    # The coldplug "add" at boot queues power-ac, which waits for basic.target.
    SUBSYSTEM=="power_supply", KERNEL=="macsmc-ac", ACTION=="add|change", ATTR{online}=="1", RUN+="${config.systemd.package}/bin/systemctl --no-block start power-ac.service"
    SUBSYSTEM=="power_supply", KERNEL=="macsmc-ac", ACTION=="add|change", ATTR{online}=="0", RUN+="${config.systemd.package}/bin/systemctl --no-block stop power-ac.service"
  '';

  # A top-up (EnableChargeThreshold(false), from the desk) lasts until the
  # battery is full or the Mac is unplugged, whichever comes first. The timer
  # covers a missed uevent.
  systemd.services.charge-limit-rearm = {
    description = "Re-enable the 80% charge limit after a top-up";
    after = [ "upower.service" ];
    path = [ config.systemd.package ];
    serviceConfig.Type = "oneshot";
    # The status and capacity rules match every change uevent while the
    # battery is full, so bursts are normal; the script is idempotent.
    unitConfig.StartLimitIntervalSec = 0;
    script = ''
      enabled=$(busctl get-property org.freedesktop.UPower ${upowerBattery} \
        org.freedesktop.UPower.Device ChargeThresholdEnabled)
      [ "$enabled" = "b false" ] || exit 0

      battery=/sys/class/power_supply/macsmc-battery
      if [ "$(cat $battery/status)" = Full ] \
        || [ "$(cat $battery/capacity)" -ge 100 ] \
        || [ "$(cat /sys/class/power_supply/macsmc-ac/online)" = 0 ]; then
        busctl call org.freedesktop.UPower ${upowerBattery} \
          org.freedesktop.UPower.Device EnableChargeThreshold b true
      fi
    '';
  };

  systemd.timers.charge-limit-rearm = {
    description = "Re-enable the 80% charge limit after a top-up";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "5min";
      OnUnitActiveSec = "5min";
    };
  };

  # tuned-ppd serves the PPD D-Bus API and swaps the tuned profile when
  # UPower's OnBattery changes, keeping the PPD profile, so the battery preset
  # survives a stretch on AC. It refuses a map that is not one-to-one, so on
  # AC each PPD profile gets its own alias of ns-desktop.
  services.tuned = {
    enable = true;
    ppdSupport = true;
    ppdSettings = {
      main = {
        default = "balanced";
        battery_detection = true;
      };
      profiles = {
        power-saver = "ns-desktop-efficient";
        balanced = "ns-desktop";
        performance = "ns-desktop-performance";
      };
      battery = {
        power-saver = "ns-efficient";
        balanced = "ns-balanced";
        performance = "ns-performance";
      };
    };
    # tuned applies its recommended profile before tuned-ppd's first switch;
    # the stock ones set governors or EPP that Aurora rules out.
    recommend.ns-balanced = { };
    # Never the performance governor: Aurora measured +42% idle power from it
    # with no throughput gain.
    profiles = {
      ns-balanced.cpu.governor = "schedutil";
      # Its CPU cap is aurora-power-budget's, which acts on PPD power-saver.
      # On top, system services are capped at E-core capacity (485 of 1024
      # on T6001): their wakeups land on the E cores, and one that stays on a
      # P core runs at the matching OPP, so background bursts (nix-daemon,
      # comin, journald) don't wake a P cluster. tuned restores the old value
      # when it leaves the profile. The session (user.slice) is not capped.
      ns-efficient = {
        main.include = "ns-balanced";
        sysfs."/sys/fs/cgroup/system.slice/cpu.uclamp.max" = "47.36";
      };
      ns-performance.main.include = "ns-balanced";
      ns-desktop.main.include = "ns-balanced";
      ns-desktop-efficient.main.include = "ns-desktop";
      ns-desktop-performance.main.include = "ns-desktop";
    };
  };

  # The budget caps CPUs whenever the PPD profile is power-saver, AC or not.
  # power-ac stops it on AC; the condition keeps a boot or a switch on AC from
  # starting it. Not Conflicts=: that is two-way, and a restart of the budget
  # on AC would stop power-ac. Not ConditionACPower=: systemd also counts the
  # USB-C ports' power supplies, and the udev rules follow macsmc-ac.
  aurora.powerBudget.enable = true;
  systemd.services.aurora-power-budget.serviceConfig.ExecCondition =
    "${pkgs.gnugrep}/bin/grep -qx 0 /sys/class/power_supply/macsmc-ac/online";

  # Runs while macsmc-ac is online (the udev rules above). multi-user.target
  # wants it too, so a switch that adds it starts it on AC. The block inhibitor
  # makes logind ignore the lid and refuse sleep; root can still override it.
  # idle is left out: hypridle reads a logind idle block as "inhibit every
  # listener". comin polls only while it runs (custom.autoDeploy.pollWhile in
  # default.nix).
  systemd.services.power-ac = {
    description = "On AC, the Mac is a desktop";
    wantedBy = [ "multi-user.target" ];
    # When both start together, ExecStartPre's stop must not land while the
    # budget's ExecCondition runs: systemd counts a SIGTERMed condition as a
    # failure.
    after = [ "aurora-power-budget.service" ];
    serviceConfig = {
      ExecCondition = "${pkgs.gnugrep}/bin/grep -qx 1 /sys/class/power_supply/macsmc-ac/online";
      ExecStartPre = "${config.systemd.package}/bin/systemctl --no-block stop aurora-power-budget.service";
      ExecStart = "${config.systemd.package}/bin/systemd-inhibit --what=handle-lid-switch:sleep --mode=block --who=power-ac '--why=On AC, the Mac is a desktop' ${pkgs.coreutils}/bin/sleep infinity";
      # "-": during shutdown the start is refused.
      ExecStopPost = "-${config.systemd.package}/bin/systemctl --no-block start aurora-power-budget.service";
    };
  };
}
