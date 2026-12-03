# optimise-for <flags> <pkg>: pkg rebuilt with -O2 and the given CPU flags
# (e.g. "-march=znver4 -mtune=znver4") added to NIX_CFLAGS_COMPILE.
# NIX_CXXFLAGS_COMPILE becomes the package's NIX_CFLAGS_COMPILE plus the same
# flags: a NIX_CXXFLAGS_COMPILE the package sets itself is replaced, not kept.
flags: pkg:
pkg.overrideAttrs (oldAttrs: {
  env = (oldAttrs.env or { }) // {
    NIX_CFLAGS_COMPILE = (oldAttrs.env.NIX_CFLAGS_COMPILE or "") + " -O2 ${flags}";
    NIX_CXXFLAGS_COMPILE = (oldAttrs.env.NIX_CFLAGS_COMPILE or "") + " -O2 ${flags}";
  };
})
