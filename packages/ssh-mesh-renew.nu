# Run by writers.writeNuBin (packages/ssh-mesh-renew.nix), which provides the
# nu shebang and the runtime PATH. A failing external command aborts the
# script, like `set -e`.

const USAGE = "ssh-mesh-renew [--force | --status]

Rotates this host's SSH mesh key (~/.ssh/mesh) and certificate
(~/.ssh/mesh-cert.pub) by sending a fresh ECDSA P-384 public key to the
signer (ssh alias mesh-ca), authenticated by the current cert.

Does nothing while the current cert has more than 23 days left and certifies
an ECDSA P-384 key, so it is safe to run daily and at login.

Options:
  --force    renew regardless of remaining validity
  --status   print the current certificate"

const RENEW_BELOW_DAYS = 23
# The key type renewals generate. A cert for any other type is renewed at the
# next run, however long it has left.
# ML-DSA (ssh-mldsa44-ed25519) once macOS ships OpenSSH >= 10.6: Apple's 10.5
# clients and NightSprings' sshd cannot use it.
# WAIT-FOR manual: none (checked 2026-12-03)
const KEY_TYPE = "ecdsa-sha2-nistp384"
const KEYGEN_ARGS = [-t ecdsa -b 384]

def keygen [path: string] {
    ^ssh-keygen -q ...$KEYGEN_ARGS -N "" -C "mesh" -f $path
}

def --wrapped main [...args: string] {
    let key = $env.HOME | path join .ssh mesh
    let cert = $"($key)-cert.pub"

    let force = match $args {
        [] => false
        ["--force"] => true
        ["--status"] => { ^ssh-keygen -L -f $cert; exit 0 }
        ["-h"] | ["--help"] => { print $USAGE; exit 0 }
        _ => { print -e $USAGE; exit 1 }
    }

    if not ($cert | path exists) {
        # No cert depends on a key of another type yet, so replace it.
        let stale = ($key | path exists) and (
            (open --raw $"($key).pub" | split row " " | first) != $KEY_TYPE
        )
        if $stale { rm -f $key $"($key).pub" }
        if not ($key | path exists) {
            ^install -d -m 700 ($env.HOME | path join .ssh)
            keygen $key
        }
        print -e $"no mesh certificate yet \(($cert)). Bootstrap it once from Nexus:
  1. copy ($key).pub to Nexus
  2. on Nexus: sudo -u sshca ssh-mesh-sign --host <principal> < mesh.pub > mesh-cert.pub
  3. copy mesh-cert.pub back to ($cert)
See docs/ssh-mesh-handbook.md."
        exit 1
    }

    # ssh-keygen prints validity in local time with no offset; under TZ=UTC
    # that time is UTC and parses unambiguously.
    let info = with-env { TZ: UTC } { ^ssh-keygen -L -f $cert } | lines
    let cert_type = $info
        | parse --regex '^\s*Type: (?<t>\S+)-cert-v01@openssh\.com user certificate'
        | get 0.t
    # "Valid: from 2026-10-07T08:28:00 to 2026-11-06T08:33:00"
    let expires = $info
        | parse --regex '^\s*Valid: from \S+ to (?<to>\S+)$'
        | get 0.to
        | $"($in)+00:00"
        | into datetime
    let valid_to = $expires | date to-timezone local | format date "%Y-%m-%dT%H:%M:%S"
    let left = $expires - (date now)
    if $left <= 0sec {
        print -e $"mesh certificate expired at ($valid_to) — bootstrap again \(see --help)"
        exit 1
    }
    if $cert_type != $KEY_TYPE {
        print $"mesh key is ($cert_type), not ($KEY_TYPE) — re-keying"
    } else if not $force and $left > ($RENEW_BELOW_DAYS * 1day) {
        print $"mesh certificate valid until ($valid_to) — nothing to do"
        exit 0
    }

    let new = $"($key).new"
    let staged = [$new $"($new).pub" $"($new)-cert.pub"]
    rm -f ...$staged
    keygen $new

    let res = open --raw $"($new).pub" | ^ssh -T -o BatchMode=yes -o ConnectTimeout=10 mesh-ca | complete
    print -e -n $res.stderr
    if $res.exit_code != 0 {
        rm -f ...$staged
        print -e "could not reach the signer via mesh-ca"
        exit 1
    }
    $res.stdout | save -f --raw $"($new)-cert.pub"

    # The cert must certify the key just generated, not something else.
    let cert_fp = ^ssh-keygen -L -f $"($new)-cert.pub"
        | complete
        | get stdout
        | lines
        | parse --regex '^\s*Public key: [A-Z0-9-]* (?<fp>SHA256:[^ ]*)'
        | get -o 0.fp
    let key_fp = ^ssh-keygen -l -f $"($new).pub" | split row " " | get 1
    if $cert_fp == null or $cert_fp != $key_fp {
        rm -f ...$staged
        print -e "signer returned an invalid certificate"
        exit 1
    }

    mv -f $new $key
    mv -f $"($new).pub" $"($key).pub"
    mv -f $"($new)-cert.pub" $cert
    ^ssh-keygen -L -f $cert | lines | where $it =~ 'Key ID|Valid' | each { print } | ignore
}
