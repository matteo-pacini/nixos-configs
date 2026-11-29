{
  buildHomeAssistantComponent,
  fetchFromGitHub,
}:

buildHomeAssistantComponent rec {
  owner = "matteo-pacini";
  domain = "metron";
  version = "0.7.5";

  src = fetchFromGitHub {
    inherit owner;
    repo = "metron";
    tag = "v${version}";
    hash = "sha256-yvzFO79U69dPa3RbCfy9VKHU09Eb549OVId31WaGk3o=";
  };
}
