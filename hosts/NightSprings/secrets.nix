{
  age.secrets."nightsprings/atticus-netrc".file = ../../secrets/nightsprings/atticus-netrc.age;
  age.secrets."openrouter.env" = {
    file = ../../secrets/shared/openrouter.env.age;
    owner = "matteo"; # opencode launcher runs as the user; default root:root 0400 would block it
  };
}
