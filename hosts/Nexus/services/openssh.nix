{ lib, ... }:
{
  custom.sshMesh.enable = true;

  # Password login for matteo from the HOME VLAN only (installer ISO restore
  # path). Tailnet (100.64.0.0/10) and WAN sources never match this block, so
  # they stay key-only. Requires matteo to have a password on Nexus
  # (mutableUsers: set once with `passwd`). Keyboard-interactive stays off
  # globally (modules/nixos/ssh-mesh.nix): it routes to the same PAM auth stack
  # and, with unixAuth forced on below, would become password login from any
  # source.
  services.openssh.extraConfig = ''
    Match User matteo Address 192.168.10.0/24
      PasswordAuthentication yes
  '';

  # NixOS ties security.pam.services.sshd.unixAuth to the *global*
  # PasswordAuthentication (false here), which strips pam_unix from the sshd
  # PAM auth stack — leaving only pam_deny. That makes the Match-block
  # password path above impossible: PAM denies before the password is ever
  # checked. Force pam_unix back into the auth stack; the SSH-layer Match
  # block is the gate for who may actually use password auth.
  security.pam.services.sshd.unixAuth = lib.mkForce true;
}
