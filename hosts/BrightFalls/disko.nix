# Disk configuration for BrightFalls (physical machine)
#
# Hardware: Minisforum UM890 Pro (Zen4) + DEG1 eGPU Dock
# Single 4TB NVMe, full-disk encryption: one LUKS2 container holding an
# LVM volume group with swap and one btrfs pool. The subvolumes share the
# pool's free space, so nothing needs resizing between them.
#
# Layout:
#   - boot: 2GB   vfat  EFI System Partition
#   - luks: rest  LUKS2 "cryptroot" (AES-256-XTS, argon2id)
#       └ LVM VG "brightfalls"
#           - swap:  36GB   swap   Hibernation support
#           - main:  rest   btrfs  "brightfalls", zstd:1
#               - @nix      /nix
#               - @persist  /persist  System state kept across boots
#               - @home     /home
#               - @games    /games    Steam library
#               - @tmp      /tmp
#   - /: tmpfs (4GB)
#
# / is tmpfs so that system state survives a reboot only if it is declared
# or listed in impermanence.nix (bound from /persist).
#
# Security:
#   - LUKS2 with argon2id at a fixed cost (4GB memory, 4 iterations, 4
#     threads) — brute-force hostile
#   - AES-256-XTS (--key-size 512): ~128-bit effective post-Grover,
#     i.e. quantum-resistant; purely symmetric, no TPM/PKI involved
#   - LVM lives *inside* the container: volume names/sizes not visible at rest
#
# Install:
#   1. Check `device` below is the NVMe's by-id path.
#   2. echo -n '<passphrase>' > /tmp/luks.password
#   3. sudo disko --mode destroy,format,mount   (WIPES DISK)
#   4. Put the SSH host keys and the initrd key under /mnt/persist
#      (paths in impermanence.nix and hardware.nix)
#   5. sudo nixos-install --flake ...
#
{ ... }:
{
  disko.devices = {
    disk = {
      nvme = {
        type = "disk";
        device = "/dev/disk/by-id/nvme-CT4000P310SSD8_25184FF48CDC";
        content = {
          type = "gpt";
          partitions = {

            # Part 1: EFI Boot partition - 2GB - vfat
            # 2G: 5 generations x (kernel + initrd) + memtest, with room to spare
            boot = {
              size = "2G";
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };

            luks = {
              size = "100%";
              content = {
                type = "luks";
                name = "cryptroot";
                # Install-time only; boot unlock prompts for the passphrase
                passwordFile = "/tmp/luks.password";
                settings = {
                  allowDiscards = true;
                  # Default is 3 attempts, after which nothing re-prompts and
                  # the /nix and /persist device wait below never ends.
                  crypttabExtraOpts = [ "tries=0" ];
                };
                extraFormatArgs = [
                  "--type"
                  "luks2"
                  "--cipher"
                  "aes-xts-plain64"
                  "--hash"
                  "sha512"
                  "--key-size"
                  "512"
                  "--pbkdf"
                  "argon2id"
                  "--pbkdf-memory"
                  "4194304"
                  "--pbkdf-parallel"
                  "4"
                  # --pbkdf-memory is only a ceiling: with a time target
                  # (--iter-time) cryptsetup's benchmark lowers it, to 3.0 GiB
                  # on this machine. A fixed iteration count skips the
                  # benchmark and keeps the full 4 GiB.
                  "--pbkdf-force-iterations"
                  "4"
                  "--sector-size"
                  "4096"
                ];
                content = {
                  type = "lvm_pv";
                  vg = "brightfalls";
                };
              };
            };

          };
        };
      };
    };

    lvm_vg = {
      brightfalls = {
        type = "lvm_vg";
        lvs = {

          # Swap volume - 36GB (hibernation: RAM + headroom)
          swap = {
            size = "36G";
            content = {
              type = "swap";
              resumeDevice = true;
            };
          };

          # disko creates "100%" sizes after the fixed ones
          main = {
            size = "100%FREE";
            content = {
              type = "btrfs";
              extraArgs = [
                "-f"
                "-L"
                "brightfalls"
              ];
              subvolumes =
                let
                  options = [
                    "compress=zstd:1"
                    "noatime"
                  ];
                  # The volume only appears once the LUKS passphrase is typed.
                  # With the default 90 s device timeout, a slow unlock drops
                  # stage 1 into emergency mode and kills the Plymouth prompt.
                  initrdOptions = options ++ [ "x-systemd.device-timeout=infinity" ];
                in
                {
                  "@nix" = {
                    mountpoint = "/nix";
                    mountOptions = initrdOptions;
                  };
                  "@persist" = {
                    mountpoint = "/persist";
                    mountOptions = initrdOptions;
                  };
                  "@home" = {
                    mountpoint = "/home";
                    mountOptions = options;
                  };
                  "@games" = {
                    mountpoint = "/games";
                    mountOptions = options;
                  };
                  "@tmp" = {
                    mountpoint = "/tmp";
                    mountOptions = options;
                  };
                };
            };
          };

        };
      };
    };

    nodev = {
      "/" = {
        fsType = "tmpfs";
        mountOptions = [
          "size=4G"
          "mode=755"
        ];
      };
    };
  };
}
