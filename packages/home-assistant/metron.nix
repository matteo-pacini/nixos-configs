{
  buildHomeAssistantComponent,
  fetchFromGitHub,
}:

buildHomeAssistantComponent rec {
  owner = "matteo-pacini";
  domain = "metron";
  version = "0.7.6";

  src = fetchFromGitHub {
    inherit owner;
    repo = "metron";
    tag = "v${version}";
    hash = "sha256-ILI5zng0klPB3g9nJhxS6Zl3iKT5PNCTPvwqunC4a7o=";
  };
}
