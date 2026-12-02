{
  age.secrets."worklaptop/attic-netrc".file = ../../secrets/worklaptop/attic-netrc.age;
  age.secrets."openrouter.env" = {
    file = ../../secrets/shared/openrouter.env.age;
    owner = "matteo.pacini"; # opencode launcher runs as the user; default root:root 0400 would block it
  };
}
