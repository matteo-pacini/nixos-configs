(
  self: super:
  let
    optimizedForWorkLaptop = import ../lib/optimise-for.nix "-mcpu=apple-m4";
  in
  {
    qemu = optimizedForWorkLaptop (
      super.qemu.override ({
        hostCpuTargets = [
          "aarch64-softmmu"
        ];
      })
    );

    docker = optimizedForWorkLaptop super.docker;
    colima = optimizedForWorkLaptop super.colima;

  }
)
