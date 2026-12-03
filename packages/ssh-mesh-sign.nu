# Run by writers.writeNuBin (packages/ssh-mesh-sign.nix), which provides the
# nu shebang, the runtime PATH and MESH_CA_KEY / MESH_TRUSTED_CAS /
# MESH_PRINCIPALS / MESH_USER_KEY_TYPES. A failing external command aborts the
# script, like `set -e`.

const USAGE = "ssh-mesh-sign [--host <principal>]

Reads one public key on stdin and writes a mesh user certificate to stdout.
The key types it accepts are userKeyTypes in lib/ssh-mesh.nix.

Over SSH (ForceCommand for the sshca user): the source host is the key ID
of the certificate the caller authenticated with. Arguments are ignored.

Locally (bootstrap, run as sshca): --host names the source host.
  sudo -u sshca ssh-mesh-sign --host worklaptop < mesh.pub > mesh-cert.pub"

# What `ssh-keygen -l` must report for each key type the signer can certify.
# A type in MESH_USER_KEY_TYPES but not here is refused.
# ssh-mldsa44-ed25519 joins once macOS ships OpenSSH >= 10.6.
# WAIT-FOR manual: none (checked 2026-12-03)
const KEY_CHECKS = {
    "ecdsa-sha2-nistp384": { bits: 384, label: "(ECDSA)" }
    "ssh-ed25519": { bits: 256, label: "(ED25519)" }
}

# Exits 1. Removes tmp first when given, since exit skips any later cleanup.
def die [msg: string, --tmp: string] {
    if $tmp != null { rm -rf $tmp }
    print -e $"ssh-mesh-sign: ($msg)"
    ^logger -t ssh-mesh-sign $"refused: ($msg)" | complete | ignore
    exit 1
}

def --wrapped main [...args: string] {
    let key_id = if ($env.SSH_USER_AUTH? | default "" | is-not-empty) {
        # sshd already checked the cert against TrustedUserCAKeys; re-checking the
        # CA here keeps the signer correct even if sshca ever accepts other keys.
        let auth = open --raw $env.SSH_USER_AUTH
            | lines
            | where $it =~ '^publickey [a-z0-9-]+-cert-v01@openssh\.com '
            | get -o 0
        if $auth == null { die "caller did not authenticate with a certificate" }
        let info = $auth | split row " " | select 1 2 | str join " " | ^ssh-keygen -L -f - | lines
        let key_id = $info | parse --regex '^\s*Key ID: "(?<v>.*)"$' | get -o 0.v
        let signing_ca = $info
            | parse --regex '^\s*Signing CA: [A-Z0-9-]* (?<v>SHA256:[^ ]*)'
            | get -o 0.v
        let trusted = ^ssh-keygen -l -f $env.MESH_TRUSTED_CAS | lines | each { split row " " | get 1 }
        if $signing_ca == null or $signing_ca not-in $trusted {
            die "caller cert not signed by a mesh CA"
        }
        $key_id | default ""
    } else {
        match $args {
            ["--host" $host] => $host
            ["-h"] | ["--help"] => { print $USAGE; exit 0 }
            _ => { print -e $USAGE; exit 1 }
        }
    }

    let principals = open $env.MESH_PRINCIPALS
        | transpose id names
        | where id == $key_id
        | get -o 0.names
        | default []
        | str join ","
    if ($principals | is-empty) { die $"unknown host '($key_id)'" }

    let accepted = $env.MESH_USER_KEY_TYPES | split row "," | where $it in ($KEY_CHECKS | columns)
    let pub = ^head -c 4096 | lines | get -o 0 | default ""
    let key_type = $pub
        | parse --regex '^(?<t>[a-z0-9@.-]+) [A-Za-z0-9+/]+=*(?: .*)?$'
        | get -o 0.t
    if $key_type == null or $key_type not-in $accepted {
        die $"stdin is not a public key of an accepted type \(($accepted | str join ', '))"
    }

    let tmp = mktemp -d
    $"($pub)\n" | save -f $"($tmp)/key.pub"
    let fp = ^ssh-keygen -l -f $"($tmp)/key.pub" | complete
    if $fp.exit_code != 0 { die --tmp $tmp "stdin is not a valid public key" }
    # "384 SHA256:… comment (ECDSA)": the size and family ssh-keygen decoded from
    # the key blob, not the type name the caller wrote in front of it.
    let fields = $fp.stdout | str trim | split row " "
    let want = $KEY_CHECKS | get $key_type
    if ($fields | first) != ($want.bits | into string) or ($fields | last) != $want.label {
        die --tmp $tmp $"stdin is not a valid ($key_type) key"
    }

    let serial = date now | format date "%s"
    # -5m: tolerate client clocks slightly behind Nexus.
    let signed = ^ssh-keygen -q -s $env.MESH_CA_KEY -I $key_id -n $principals -V "-5m:+30d" -z $serial $"($tmp)/key.pub" | complete
    if $signed.exit_code != 0 { die --tmp $tmp $"signing failed: ($signed.stderr | str trim)" }
    ^cat $"($tmp)/key-cert.pub"
    rm -rf $tmp
    ^logger -t ssh-mesh-sign $"signed key_id=($key_id) serial=($serial) principals=($principals) type=($key_type)" | complete | ignore
}
