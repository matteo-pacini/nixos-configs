# Run by writers.writeNuBin (packages/rotate-github-key.nix), which provides
# the nu shebang and the runtime PATH. A failing external command aborts the
# script, like `set -e`.

const REPO_HTTPS = "https://github.com/matteo-pacini/nixos-configs.git"
const REPO_SSH = "git@github.com:matteo-pacini/nixos-configs"
const HOSTS = "BrightFalls|Nexus|NightSprings|NightSprings-NixOS|WorkLaptop"

const USAGE = "rotate-github-key [--dry-run] [--host <FlakeHost>]

Rotates this host's GitHub SSH key (~/.ssh/github):
  0. logs gh in to github.com with the scopes below, and clones
     nixos-configs if it is missing
  1. generates a fresh ed25519 keypair (old key kept until verified)
  2. uploads the new public key to GitHub (authentication + signing)
  3. verifies SSH auth against github.com
  4. deletes this host's old GitHub-side keys (title: github-<host>)
  5. updates allowedSignersContent in nixos-configs, commits, pushes,
     rebuilds

Options:
  --dry-run   run read-only checks, print mutating commands instead of running them
  --host      override host detection (BrightFalls|Nexus|NightSprings|NightSprings-NixOS|WorkLaptop)

Needs a gh token with admin:public_key and admin:ssh_signing_key;
step 0 runs gh auth login or gh auth refresh to get it."

def --wrapped mutate [...cmd: string] {
    if $env.DRY_RUN {
        print $"[dry-run] ($cmd | str join ' ')"
    } else {
        print $"+ ($cmd | str join ' ')"
        run-external ...$cmd
    }
}

# Runs an interactive gh auth command. Everything after it talks to the GitHub
# API, so a dry run stops here, as does a run without a terminal to prompt on.
def --wrapped gh-auth [...cmd: string] {
    if $env.DRY_RUN {
        print $"[dry-run] ($cmd | str join ' ')"
        print "dry run stops here: the remaining checks need that login"
        exit 0
    }
    if not (is-terminal --stdin) {
        print -e $"no terminal to log in on — run this, then rerun rotate-github-key:\n  ($cmd | str join ' ')"
        exit 1
    }
    mutate ...$cmd
}

# The active github.com account as `gh auth status --json hosts` reports it,
# or null when it is missing or its token is not valid.
def gh-account [] {
    ^gh auth status --active --hostname github.com --json hosts
    | from json
    | get hosts
    | get -o "github.com"
    | default []
    | where state == success
    | get 0?
}

def restore-old-key [key: string] {
    if ($"($key).old" | path exists) {
        mv -f $"($key).old" $key
        if ($"($key).old.pub" | path exists) { mv -f $"($key).old.pub" $"($key).pub" }
    }
}

def --wrapped main [...args: string] {
    $env.DRY_RUN = false
    mut host_override = ""
    mut rest = $args
    while ($rest | is-not-empty) {
        match $rest.0 {
            "--dry-run" => { $env.DRY_RUN = true }
            "--host" => {
                if ($rest | length) < 2 { print -e "--host needs a value"; exit 1 }
                $host_override = $rest.1
                $rest = $rest | skip 1
            }
            "-h" | "--help" => { print $USAGE; exit 0 }
            $arg => {
                print -e $"unknown argument: ($arg)"
                print -e $USAGE
                exit 1
            }
        }
        $rest = $rest | skip 1
    }

    # Darwin hostnames are not managed by nix — if detection fails there, use --host.
    let name = if $host_override != "" { $host_override } else { (uname).nodename } | split row "." | first
    let host = match ($name | str lowercase) {
        "brightfalls" => { flake: BrightFalls, nixfile: "hosts/BrightFalls/users/matteo/git.nix" }
        "nightsprings" => { flake: NightSprings, nixfile: "hosts/NightSprings/users/matteo/git.nix" }
        "nightsprings-nixos" => { flake: NightSprings-NixOS, nixfile: "hosts/NightSprings-NixOS/users/matteo/git.nix" }
        "worklaptop" => { flake: WorkLaptop, nixfile: "hosts/WorkLaptop/users/matteo.pacini/git.nix" }
        "nexus" => { flake: Nexus, nixfile: "hosts/Nexus/users/matteo/git.nix" }
        _ => {
            if $host_override != "" {
                print -e $"unknown --host '($name)' — valid values: ($HOSTS | str replace --all '|' ' | ')"
            } else {
                print -e $"hostname '($name)' \(detected via uname -n) does not match a known host"
                print -e $"recover with: rotate-github-key --host <($HOSTS)>"
            }
            exit 1
        }
    }
    let flake_host = $host.flake
    let nixfile = $host.nixfile

    let repo = $env.NIXOS_CONFIGS_REPO? | default "" | if ($in | is-empty) { $env.HOME | path join Repositories nixos-configs } else { $in }
    let key = $env.HOME | path join .ssh github
    let title = $"github-($flake_host | str lowercase)"

    print $"host: ($flake_host) | key: ($key) | github key title: ($title)"
    if $env.DRY_RUN {
        print "DRY RUN — no changes will be made"
    }

    # Step 0: gh login and token scopes.
    let scopes = [admin:public_key admin:ssh_signing_key]
    mut account = gh-account
    if $account == null {
        print "gh is not logged in to github.com"
        # https: with ssh, gh login offers to generate and upload a key of its own.
        gh-auth gh auth login --hostname github.com --git-protocol https --scopes ($scopes | str join ",")
        $account = gh-account
        if $account == null { print -e "gh login did not succeed"; exit 1 }
    }
    let have = $account.scopes | split row "," | str trim
    let missing = $scopes | where $it not-in $have
    if ($missing | is-not-empty) {
        print $"gh token is missing scopes: ($missing | str join ', ')"
        gh-auth gh auth refresh --hostname github.com --scopes ($missing | str join ",")
    }

    # Step 5 pushes from this checkout. Cloned now, before anything changes on
    # GitHub, and over HTTPS (the repo is public) because a fresh host has no
    # key yet. origin is then SSH: step 5 runs only after the new key is
    # verified, and pushes with it.
    if not ($repo | path join .git | path exists) {
        mutate mkdir -p ($repo | path dirname)
        mutate git clone $REPO_HTTPS $repo
        mutate git -C $repo remote set-url origin $REPO_SSH
    }

    # Collect this host's current GitHub-side key ids (deleted only after the new
    # key is uploaded and verified — no auth-less window).
    let old_auth_ids = ^gh api user/keys | from json | where title == $title | get id
    let old_sign_ids = ^gh api user/ssh_signing_keys | from json | where title == $title | get id
    if ($old_auth_ids | is-empty) and ($old_sign_ids | is-empty) {
        print $"note: no GitHub keys titled '($title)' — keys predating this tool must be deleted manually:"
        print "  gh api user/keys --jq '.[] | [.id, .title] | @tsv'"
        print "  gh api user/ssh_signing_keys --jq '.[] | [.id, .title] | @tsv'"
    }

    mutate mkdir -p -m 700 ($env.HOME | path join .ssh)
    if ($key | path exists) {
        mutate mv $key $"($key).old"
    }
    if ($"($key).pub" | path exists) {
        mutate mv $"($key).pub" $"($key).old.pub"
    }
    mutate ssh-keygen -t ed25519 -N "" -C $title -f $key

    let new_pub = if $env.DRY_RUN {
        "ssh-ed25519 <NEW-PUBLIC-KEY>"
    } else {
        open --raw $"($key).pub" | str trim | split row " " | first 2 | str join " "
    }

    # Auth and signing are separate GitHub-side resources; the same public key
    # must be uploaded once per type.
    mutate gh ssh-key add $"($key).pub" --title $title --type authentication
    mutate gh ssh-key add $"($key).pub" --title $title --type signing

    if $env.DRY_RUN {
        print $"[dry-run] ssh -T -i ($key) -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new git@github.com"
    } else {
        # ssh -T exits 1 against github.com even on success — match the banner.
        # accept-new: don't hang on fresh installs with an empty known_hosts.
        let res = ^ssh -T -i $key -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new git@github.com | complete
        let ssh_out = $"($res.stdout)($res.stderr)"
        if not ($ssh_out | str contains "successfully authenticated") {
            print -e $ssh_out
            print -e "verification FAILED — restoring previous key. The new key was left on GitHub for inspection."
            restore-old-key $key
            exit 1
        }
        print "new key verified against github.com"
    }

    for id in $old_auth_ids {
        mutate gh api -X DELETE $"user/keys/($id)"
    }
    for id in $old_sign_ids {
        mutate gh api -X DELETE $"user/ssh_signing_keys/($id)"
    }
    mutate rm -f $"($key).old" $"($key).old.pub"

    # Missing only in a dry run, which printed the clone instead.
    if not $env.DRY_RUN or ($repo | path exists) {
        cd $repo
    }
    # --autostash: tolerate a dirty tree (unrelated WIP); only $nixfile is committed
    mutate git pull --rebase --autostash
    # allowedSignersContent holds a single '* ssh-ed25519 <base64>' line.
    mutate sed -i.bak $"s|\\* ssh-ed25519 [A-Za-z0-9+/=]*|* ($new_pub)|" $nixfile
    mutate rm $"($nixfile).bak"
    if not $env.DRY_RUN and (^git diff --quiet -- $nixfile | complete).exit_code == 0 {
        print -e $"expected ($nixfile) to change but it did not — aborting before commit"
        exit 1
    }
    mutate git add $nixfile
    mutate git commit -m $"chore\(($flake_host | str lowercase)): rotate github ssh key"
    mutate git push
    # Rebuild only refreshes the local allowed_signers file (verification);
    # signing itself already uses the new key via the unchanged ~/.ssh paths.
    if (uname).kernel-name == "Darwin" {
        mutate sudo darwin-rebuild switch --flake $".#($flake_host)"
    } else {
        mutate sudo nixos-rebuild switch --flake $".#($flake_host)"
    }
}
