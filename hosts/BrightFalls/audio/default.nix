_: {
  services.pulseaudio.enable = false;

  security.rtkit.enable = true;

  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
  };

  # The dock's Modi 2 DAC, Blue microphone and surround sinks.
  custom.desk.audio.dock = {
    enable = true;
    surround = true;
  };
  custom.desk.audio.noiseFilter = true;

  # Bit-perfect playback to the Modi 2 (modules/nixos/desk-audio): let
  # PipeWire follow the source sample rate so no resampling happens for
  # 44.1/48/88.2/96 kHz material, the DAC's native rates.
  services.pipewire.extraConfig.pipewire = {
    "10-clock-rate" = {
      "context.properties" = {
        # default.clock.rate intentionally omitted — without a fixed default,
        # the graph rate follows the first stream that comes in, which gives
        # bit-perfect rates for 44.1, 48, 88.2, 96 kHz sources.
        "default.clock.allowed-rates" = [
          44100
          48000
          88200
          96000
        ];
      };
    };

    # Resampling quality. Rate-follow keeps resampling rare (only when streams
    # at different rates mix), so quality 10 is a comfortable middle ground —
    # quality 14 costs 2-3x CPU for negligible audible improvement.
    "20-resampling" = {
      "context.properties" = {
        "resample.quality" = 10;
      };
    };

    # Buffer/quantum: 1024 samples (~21 ms at 48 kHz) is stable for the USB1
    # Modi 2. Min == default keeps apps from negotiating tiny buffers that xrun
    # on the C-Media chip; max allows high-latency apps (e.g. media players) to
    # request larger ones.
    "30-quantum" = {
      "context.properties" = {
        "default.clock.quantum" = 1024;
        "default.clock.min-quantum" = 1024;
        "default.clock.max-quantum" = 8192;
      };
    };
  };

  services.pipewire.wireplumber.extraConfig."50-alsa-config" = {
    "monitor.alsa.rules" = [
      # GPU HDMI/DP audio: the dGPU (Navi 21) and the iGPU.
      {
        matches = [
          { "device.name" = "alsa_card.pci-0000_07_00.1"; }
          { "device.name" = "alsa_card.pci-0000_0a_00.1"; }
        ];
        actions = {
          "update-props" = {
            "device.disabled" = true;
          };
        };
      }
    ];
  };

  # Bluetooth A2DP codecs offered: SBC, SBC XQ and AAC only. A phone streaming
  # to this machine that negotiated LDAC never settled with BlueZ 5.87: BlueZ
  # could not parse the phone's stream reject ("Too small packet for
  # stream_rej"), the transport was recreated about once a second, and no
  # sound played. With LDAC and aptX not offered, the phone negotiates AAC and
  # plays. This list is global, since this WirePlumber version has no
  # per-device codec list, so Bluetooth headphones lose LDAC and aptX too:
  # revisit it if such headphones are paired.
  services.pipewire.wireplumber.extraConfig."51-bluez-codecs" = {
    "monitor.bluez.properties" = {
      "bluez5.codecs" = [
        "sbc"
        "sbc_xq"
        "aac"
      ];
    };
  };
}
