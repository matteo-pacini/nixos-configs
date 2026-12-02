{
  flake.modules.homeManager.opencode =
    {
      config,
      lib,
      pkgs,
      osConfig,
      ...
    }:
    let
      cfg = config.custom.opencode;

      privacyRouting = {
        zdr = true;
        data_collection = "deny";
      };

      opencodeConfig = builtins.toJSON {
        "$schema" = "https://opencode.ai/config.json";
        autoupdate = false;
        # The main model is picked at runtime via /models (full models.dev
        # catalog). The hidden maintenance agents otherwise run on that model, so
        # they are pinned to cheap ones. Compaction needs a context as large as
        # the session's: a 1M-context model, not glm-4.7-flash (131k).
        agent.title.model = "openrouter/z-ai/glm-4.7-flash";
        agent.summary.model = "openrouter/z-ai/glm-4.7-flash";
        agent.compaction.model = "openrouter/deepseek/deepseek-v4.1-flash";
        # Privacy: route every OpenRouter request only to Zero-Data-Retention,
        # no-training providers. Provider-level `options` is spread into the shared
        # OpenRouter SDK client, whose `extraBody` is merged into every request —
        # so this covers all models without enumerating them (model-level
        # `options.provider` would only apply to models listed in this file).
        provider.openrouter.options.extraBody.provider = privacyRouting;
        # Try the ZDR endpoints that are cheapest for cache-heavy agent sessions
        # first, ranked on cached-input price as much as on uncached input; the
        # default load balancing can favour endpoints with a low input price but an
        # expensive cache read. Prices move, so re-check the ranking against
        # https://openrouter.ai/api/v1/models/deepseek/deepseek-v4.1-flash/endpoints.
        # A model-level `options.provider` is merged into the request's `provider`
        # with the global extraBody's keys winning, so it can add routing but not
        # change the privacy flags (to change one, see the Gemini entry below).
        # An explicit order turns off OpenRouter's sticky cache routing, so the
        # most reliable cheap endpoints go first: a failed endpoint moves the turn
        # to another one, which reads the whole context uncached. The list is long
        # enough that a fallback rarely reaches default routing, which picks the
        # 0.30/1.20 tier.
        provider.openrouter.models."deepseek/deepseek-v4.1-flash".options.provider = privacyRouting // {
          order = [
            "river"
            "coreweave/fp8"
            "deepinfra/fp8/flex"
            "relace/fp4"
            "fireworks/spot"
            "deepinfra/fp8"
          ];
          allow_fallbacks = true;
        };
        # Gemini's only ZDR route is Vertex at full price; AI Studio's flex tier
        # is half, so this model alone drops ZDR. Training stays denied. Flex is
        # lower priority: turns can be slower or queued. A model-level extraBody
        # overrides the global one's keys, where options.provider could not.
        provider.openrouter.models."google/gemini-4-neon".options.extraBody.provider = {
          zdr = false;
          data_collection = "deny";
          order = [
            "google-ai-studio/flex"
            "google-ai-studio"
            "google-vertex/global"
          ];
          allow_fallbacks = true;
        };
      };

      # AGENTS.md mirrors the claude-code CLAUDE.md — the doc is tool-neutral.
      agentsMd = builtins.readFile ./claude-code/CLAUDE.md;

      launcher = pkgs.writeShellApplication {
        name = "opencode";
        runtimeInputs = [ pkgs.opencode ];
        text =
          lib.optionalString (cfg.openrouterKeyFile != null) ''
            if [ -r "${cfg.openrouterKeyFile}" ]; then
              set -a
              # shellcheck disable=SC1090,SC1091
              . "${cfg.openrouterKeyFile}"
              set +a
            else
              echo "opencode: ${cfg.openrouterKeyFile} unreadable; run 'opencode auth login' or deploy the agenix secret" >&2
            fi
          ''
          + ''
            exec opencode "$@"
          '';
      };
    in
    {
      options.custom.opencode = {
        enable = lib.mkEnableOption "opencode with OpenRouter ZDR provider config";

        openrouterKeyFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = lib.attrByPath [
            "age"
            "secrets"
            "openrouter.env"
            "path"
          ] null osConfig;
          defaultText = lib.literalExpression ''osConfig.age.secrets."openrouter.env".path or null'';
          description = "Env file defining OPENROUTER_API_KEY, sourced by the launcher. Defaults to the agenix path of the shared openrouter.env secret.";
        };
      };

      config = lib.mkIf cfg.enable {
        home.packages = [ launcher ];
        xdg.configFile."opencode/opencode.json".text = opencodeConfig;
        xdg.configFile."opencode/AGENTS.md".text = agentsMd;

        # Drops the legacy herdr TUI's opencode integration: a server plugin, two
        # TUI plugins and the tui.jsonc / cli.json entries that load them. All
        # were written at runtime, so Home Manager never owned them; they need the
        # TUI's socket and do nothing without it. Other entries in those files are
        # kept, and a file left empty is removed.
        home.activation.opencodeHerdrCleanup = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          dir="${config.xdg.configHome}/opencode"
          run rm -rf "$dir/plugins/herdr-agent-state.js" "$dir/herdr-tui-session.js" "$dir/herdr-opencode"
          for f in tui.jsonc:plugin:./herdr-tui-session.js cli.json:plugins:./herdr-opencode; do
            file="$dir/''${f%%:*}" rest="''${f#*:}" key="''${rest%%:*}" entry="''${rest#*:}"
            [ -f "$file" ] || continue
            tmp=$(mktemp)
            if ${lib.getExe pkgs.jq} --arg key "$key" --arg entry "$entry" '
              if has($key) then .[$key] |= map(select(. != $entry)) | if .[$key] == [] then del(.[$key]) else . end else . end
            ' "$file" > "$tmp"; then
              if [ "$(${lib.getExe pkgs.jq} -c . "$tmp")" = "{}" ]; then run rm -f "$file"; else run mv "$tmp" "$file"; fi
            fi
            rm -f "$tmp"
          done
        '';
      };
    };
}
