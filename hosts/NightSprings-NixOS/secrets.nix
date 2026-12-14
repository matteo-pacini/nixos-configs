{
  age.secrets."nightsprings-nixos/atticus-netrc".file =
    ../../secrets/nightsprings-nixos/atticus-netrc.age;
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
  # Read by desk-weather, which the Quickshell weather panel runs.
  age.secrets."shared/weather" = {
    file = ../../secrets/shared/weather.age;
    owner = "matteo";
  };
}
