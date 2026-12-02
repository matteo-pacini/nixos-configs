# Secrets the desk reads (calendar sync, weather panel), owned by the host's
# main user.
{
  flake.modules.nixos.desk-secrets =
    { config, ... }:
    let
      owned = name: {
        file = ../../secrets/${name}.age;
        owner = config.custom.host.user;
      };
    in
    {
      # Read by the calendar-sync user service and the Quickshell panel.
      age.secrets."shared/caldav-url" = owned "shared/caldav-url";
      age.secrets."shared/caldav-user" = owned "shared/caldav-user";
      age.secrets."shared/caldav-password" = owned "shared/caldav-password";
      # Read by desk-weather, which the Quickshell weather panel runs.
      age.secrets."shared/weather" = owned "shared/weather";
    };
}
