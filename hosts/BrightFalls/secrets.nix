{
  age.secrets."brightfalls/attic-netrc".file = ../../secrets/brightfalls/attic-netrc.age;
  # matteo's password hash (users.nix); root-only, read before the users are created.
  age.secrets."brightfalls/matteo-password".file = ../../secrets/brightfalls/matteo-password.age;
  age.secrets."openrouter.env" = {
    file = ../../secrets/shared/openrouter.env.age;
    owner = "matteo"; # opencode launcher runs as the user; default root:root 0400 would block it
  };
  # Read by the calendar-sync user service and the Quickshell panel.
  age.secrets."shared/caldav-url" = {
    file = ../../secrets/shared/caldav-url.age;
    owner = "matteo";
  };
  age.secrets."shared/caldav-user" = {
    file = ../../secrets/shared/caldav-user.age;
    owner = "matteo";
  };
  age.secrets."shared/caldav-password" = {
    file = ../../secrets/shared/caldav-password.age;
    owner = "matteo";
  };
  # Read by desk-mqtt, which the Quickshell office panel runs.
  age.secrets."brightfalls/office-mqtt" = {
    file = ../../secrets/brightfalls/office-mqtt.age;
    owner = "matteo";
  };
  # Read by desk-weather, which the Quickshell weather panel runs.
  age.secrets."shared/weather" = {
    file = ../../secrets/shared/weather.age;
    owner = "matteo";
  };
}
