{
  buildHomeAssistantComponent,
  fetchFromGitHub,
  home-assistant,
}:

buildHomeAssistantComponent rec {
  owner = "eulemitkeule";
  domain = "webhook_conversation";
  version = "1.12.1";

  src = fetchFromGitHub {
    inherit owner;
    repo = "webhook-conversation";
    tag = "${version}";
    hash = "sha256-gTrid3Wa2s9jIYkdHzRYz4tHd4WrbZ63vhlb6kqTJCk=";
  };

  # No upstream issue covers recoverable error chunks; see the patch header.
  # WAIT-FOR manual: none (checked 2026-11-03)
  patches = [
    ../../hosts/Nexus/services/home-assistant/patches/webhook-conversation-stream-errors.patch
  ];

  dependencies = with home-assistant.python3Packages; [
    voluptuous-openapi
  ];

}
