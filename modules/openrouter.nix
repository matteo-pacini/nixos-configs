# The OpenRouter key opencode reads (modules/home-manager/opencode.nix),
# owned by the host's main user.
let
  openrouter =
    { config, ... }:
    {
      age.secrets."openrouter.env" = {
        file = ../secrets/shared/openrouter.env.age;
        owner = config.custom.host.user; # opencode launcher runs as the user; default root:root 0400 would block it
      };
    };
in
{
  flake.modules.nixos.openrouter = openrouter;
  flake.modules.darwin.openrouter = openrouter;
}
