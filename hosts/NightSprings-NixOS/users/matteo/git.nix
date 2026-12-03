{ ... }:
{
  custom.git = {
    enable = true;
    diffMergeTool = "nvimdiff";
    signing = {
      enable = true;
      allowedSignersContent = ''
        * ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOk0UelQH1PwwrCdUy32uPMwC6QFhG50x2XTHX/J9FJM
      '';
    };
  };

  custom.ssh = {
    enable = true;
    addKeysToAgent = "yes";
    brightfalls.initrd = true;
    github.enable = true;
    extraSettings."fpnas" = {
      HostName = "fpnas3.tailadca8a.ts.net";
      User = "fabrizio";
      Port = "2812";
    };
  };
}
