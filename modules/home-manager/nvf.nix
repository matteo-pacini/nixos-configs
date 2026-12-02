{
  flake.modules.homeManager.nvf = {
    programs.nvf = {
      enable = true;
      defaultEditor = true;
      settings.imports = [ ../_nvf ];
    };
  };
}
