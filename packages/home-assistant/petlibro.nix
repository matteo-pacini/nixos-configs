{
  buildHomeAssistantComponent,
  fetchFromGitHub,
  home-assistant,
}:

buildHomeAssistantComponent rec {
  owner = "jjjonesjr33";
  domain = "petlibro";
  version = "1.4";

  src = fetchFromGitHub {
    inherit owner;
    repo = "petlibro";
    tag = "v${version}";
    hash = "sha256-5lN53VaaMdk2/Iu9+myq3jskfEXlj8RAJvHnezdiCaY=";
  };

  # Imported at runtime but missing from the manifest's requirements.
  dependencies = with home-assistant.python3Packages; [
    python-dateutil
  ];
}
