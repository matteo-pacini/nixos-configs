{ ... }:
{
  custom.git = {
    enable = true;
    diffMergeTool = "nvimdiff";
    signing = {
      enable = true;
      allowedSignersContent = ''
        * ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILrPevTuRCf6Vv3a4G5WFxU/mFVuern2+pTQbneg3KNB
      '';
    };
    includes = [
      {
        contents = {
          user = {
            email = "matteo.pacini@transreport.co.uk";
          };
        };
        condition = "gitdir:/home/matteo/Work/";
      }
    ];
  };

  custom.ssh = {
    enable = true;
    addKeysToAgent = "yes";
    mesh.enable = true;
    mesh.host = "NightSprings-NixOS";
    brightfalls.initrd = true;
    github.enable = true;
    extraSettings."fpnas" = {
      HostName = "fpnas3.tailadca8a.ts.net";
      User = "fabrizio";
      Port = "2812";
    };
  };
}
