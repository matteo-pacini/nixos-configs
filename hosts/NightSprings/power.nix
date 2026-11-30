# NightSprings-NixOS' battery charge limit.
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
  '';

  # A top-up (EnableChargeThreshold(false), from the desk) lasts until the
  # battery is full or the Mac is unplugged, whichever comes first. The timer
  # covers a missed uevent.
  systemd.services.charge-limit-rearm = {
    description = "Re-enable the 80% charge limit after a top-up";
    after = [ "upower.service" ];
    path = [ config.systemd.package ];
    serviceConfig.Type = "oneshot";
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
}
