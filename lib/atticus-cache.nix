# The self-hosted atticus cache on Nexus, as clients reach it. Read by
# modules/shared (substituter, push and admin wrappers) and by CI, which
# configures substitution with `nix eval -f lib/atticus-cache.nix` before it
# has an atticus client.
{
  endpoint = "https://cache.matteopacini.me";
  cache = "main";
  publicKey = "main:B84TjiB8AOBzKTxl0FrrCmFeawVxaJNjU5NvzABHNBM=";
}
