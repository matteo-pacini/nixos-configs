{ ... }:
{
  custom.zsh = {
    enable = true;
    suggestionAliases = true;
    darwinAliases = true;
  };

  custom.shell-tools = {
    enable = true;
    fzf.batPreview = true;
  };

  custom.atuin = {
    syncAddress = "http://nexus.home.internal:8888";
  };
}
