(self: super: {
  # gnome-shell 50.2: racy SIGSEGV at session start in the vendored gvc
  # subproject — update_card() derefs pa_card_info.active_profile->name, but
  # pipewire-pulse can transiently report a card with zero profiles during
  # bring-up ("profiles inconsistent"), making active_profile NULL. Kills the
  # autologin session on CauldronLake.
  # Reported upstream as libgvc issue #47, with the fix in MR !38 (open as of
  # 2026-11-03); the patch header predates both. See it for full context.
  # Drop once gnome-shell vendors a gvc with the guard.
  # WAIT-FOR merged: https://gitlab.gnome.org/GNOME/libgnome-volume-control/-/merge_requests/38
  gnome-shell = super.gnome-shell.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ../patches/gnome-shell/001-gvc-null-active-profile.patch
    ];
    # The parallel g-ir-scanner runs share a writable cache under $HOME; one
    # wipes it on a cache-version mismatch while another is still moving an
    # entry in, failing the build with FileNotFoundError in cachestore.store.
    env = (old.env or { }) // {
      GI_SCANNER_DISABLE_CACHE = "1";
    };
  });
})
