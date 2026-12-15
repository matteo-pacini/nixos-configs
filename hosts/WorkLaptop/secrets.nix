{
  age.secrets."worklaptop/atticus-netrc".file = ../../secrets/worklaptop/atticus-netrc.age;
  age.secrets."openrouter.env" = {
    file = ../../secrets/shared/openrouter.env.age;
    owner = "matteo.pacini"; # opencode launcher runs as the user; default root:root 0400 would block it
  };
}
