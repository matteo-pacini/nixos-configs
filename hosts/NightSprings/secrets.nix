{
  age.secrets."nightsprings/attic-netrc".file = ../../secrets/nightsprings/attic-netrc.age;
  age.secrets."openrouter.env" = {
    file = ../../secrets/shared/openrouter.env.age;
    owner = "matteo"; # opencode launcher runs as the user; default root:root 0400 would block it
  };
}
