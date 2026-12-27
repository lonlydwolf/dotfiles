# Steady-state front door (Ansible + chezmoi verbs). Freshness is by-hand: `topgrade`.
# Recipes marked [macos] serve the mac profile, [linux] the linux-server one.
set shell := ["bash", "-euo", "pipefail", "-c"]

playbook := "ansible/site.yml"
brewfile := "home/dot_config/Brew/Brewfile"

default:
    @just --list

# preview dotfile changes
diff:
    chezmoi status
    chezmoi diff --exclude=encrypted

# apply dotfiles (diff first)
apply: diff
    chezmoi apply

# whole-system dry-run
check:
    ansible-playbook {{playbook}} --check --diff

# check the manual and drift-prone setup (read-only, offline; exit 1 if anything FAILs)
[macos]
[no-exit-message]
doctor:
    #!/usr/bin/env bash
    # Only reads files, prefs and local repo state: no writes, no network, no secret values.
    set -uo pipefail
    repo="{{justfile_directory()}}"
    fails=0
    ok()   { printf '  ok    %s\n' "$1"; }
    fail() { printf '  FAIL  %s\n        fix: %s\n' "$1" "$2"; fails=$((fails + 1)); }
    todo() { printf '  todo  %s\n' "$1"; }
    mode() { stat -L -f %Lp "$1"; }

    echo "Secrets"
    key="$HOME/.config/chezmoi/key.txt"
    want="$(sed -n 's/^[[:space:]]*recipient[[:space:]]*=[[:space:]]*"\(age1[0-9a-z]*\)".*/\1/p' "$repo/home/.chezmoi.toml.tmpl")"
    if [[ ! -e "$key" ]]; then
        todo "running without secrets: restore the age key to $key (chmod 600), then 'just apply'"
    elif ! command -v age-keygen >/dev/null 2>&1; then
        fail "age-keygen not found, cannot check the age key" "brew install age"
    elif ! have="$(age-keygen -y "$key" 2>/dev/null)"; then
        fail "$key is not a readable age identity" "check its permissions, or replace it with the backup key.txt"
    elif [[ "$have" != "$want" ]]; then
        fail "age key at $key is not the repo's key ($want)" "replace it with the backup key.txt; chezmoi apply fails on the secrets until then"
    elif [[ "$(mode "$key")" != 600 ]]; then
        fail "age key has mode $(mode "$key")" "chmod 600 $key"
    elif [[ ! -f "$HOME/.config/cgm/.env" || ! -f "$HOME/.config/secrets/api-keys" ]]; then
        fail "age key OK but the decrypted secrets are missing" "just apply"
    else
        ok "age key matches $want; secrets applied"
    fi
    for aside in "$key".rejected-*; do
        [[ -e "$aside" ]] && todo "bootstrap set aside $aside; delete it once you no longer need it"
    done

    echo "SSH"
    ssh_key="$HOME/.ssh/github_ed25519"
    readme_fp="$(grep -o 'SHA256:[A-Za-z0-9+/]\{43\}' "$repo/README.md" | head -1)"
    signers="$HOME/.config/git/allowed_signers"
    if [[ ! -f "$ssh_key" || ! -f "$ssh_key.pub" ]]; then
        fail "$ssh_key(.pub) missing" "restore the pair from backup, chmod 600 $ssh_key, then /usr/bin/ssh-add --apple-use-keychain $ssh_key"
    else
        if [[ "$(mode "$ssh_key")" == 600 ]]; then ok "$ssh_key has mode 600"
        else fail "$ssh_key has mode $(mode "$ssh_key")" "chmod 600 $ssh_key"; fi
        fp="$(ssh-keygen -lf "$ssh_key.pub" | awk '{print $2}')"
        signer_fp="$(awk '{print $3, $4}' "$signers" 2>/dev/null | ssh-keygen -lf - 2>/dev/null | awk '{print $2}')"
        if [[ "$fp" == "$readme_fp" && "$fp" == "$signer_fp" ]]; then ok "key fingerprint $fp matches allowed_signers and README"
        else fail "key $fp, allowed_signers ${signer_fp:-missing}, README ${readme_fp:-missing}" "restore the right key pair, or update allowed_signers and README together"; fi
        if ssh-add -l 2>/dev/null | grep -qF " $fp "; then ok "key loaded in ssh-agent"
        else fail "key not loaded in ssh-agent (signing and pushes fail)" "/usr/bin/ssh-add --apple-use-keychain $ssh_key"; fi
    fi

    echo "Hotkeys"
    if skhd --status 2>&1 | grep -q 'event tap active'; then ok "skhd event tap active"
    else fail "skhd event tap not active" "skhd --start-service, allow skhd under Privacy & Security → Accessibility, then 'just hotkeys'"; fi
    if yabai -m query --spaces --space >/dev/null 2>&1; then ok "yabai responding"
    else fail "yabai not responding" "yabai --start-service and allow it under Accessibility"; fi
    # Shortcuts read from com.apple.symbolichotkeys: id, keycode, modifiers. An id with no
    # saved entry means the setting was never changed, which this cannot interpret.
    prefs="$(defaults export com.apple.symbolichotkeys - 2>/dev/null)"
    hotkey() { # id → "enabled keycode modifiers", empty if not saved
        local p="AppleSymbolicHotKeys.$1" e k m
        e="$(plutil -extract "$p.enabled" raw -o - - <<<"$prefs" 2>/dev/null)" || return 0
        k="$(plutil -extract "$p.value.parameters.1" raw -o - - <<<"$prefs" 2>/dev/null)"
        m="$(plutil -extract "$p.value.parameters.2" raw -o - - <<<"$prefs" 2>/dev/null)"
        echo "$e $k $m"
    }
    check_hotkey() { # label, id, keycode, modifiers, where to set it
        local got; got="$(hotkey "$2")"
        if [[ -z "$got" ]]; then todo "$1: no saved setting; check $5"
        elif [[ "$got" == "true $3 $4" ]]; then ok "$1"
        else fail "$1 is not set" "$5"; fi
    }
    # Tinycast owns ⌘Space, so Spotlight must be off or moved; unsaved means the default (on).
    case "$(hotkey 64)" in
        ""|"true 49 1048576") fail "Spotlight still holds ⌘Space (Tinycast needs it)" \
            "System Settings → Keyboard → Keyboard Shortcuts → Spotlight → turn off Show Spotlight search" ;;
        *) ok "⌘Space free for Tinycast" ;;
    esac
    n=1
    for code in 18 19 20 21 23; do
        check_hotkey "Switch to Desktop $n on ⌥⌘$n" $((117 + n)) "$code" 1572864 \
            "System Settings → Keyboard → Keyboard Shortcuts → Mission Control → Switch to Desktop $n"
        n=$((n + 1))
    done

    echo "Unpushed work (against the last fetched origin/main)"
    for dir in "$repo" "$HOME/.config/nvim"; do
        name="$dir"; case "$dir" in "$HOME"/*) name="~${dir#"$HOME"}" ;; esac
        if ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
            fail "$name is not a repo" "just apply (clones nvim) or re-run bootstrap"; continue
        fi
        # jj-colocated: git HEAD is @-, so the working tree vs HEAD is the uncommitted @.
        dirty="$(git -C "$dir" --no-optional-locks status --porcelain | wc -l | tr -d ' ')"
        if ! git -C "$dir" rev-parse -q --verify origin/main >/dev/null; then
            fail "$name has no origin/main" "jj git fetch -R $name"; continue
        fi
        ahead="$(git -C "$dir" rev-list --count origin/main..HEAD)"
        if [[ "$dirty" == 0 && "$ahead" == 0 ]]; then ok "$name: nothing uncommitted or unpushed"
        else fail "$name: $dirty uncommitted path(s), $ahead commit(s) not on origin/main" "jj commit, then jj git push (from $name)"; fi
    done

    echo "By hand (cannot be checked)"
    todo "App Store signed in (needed by 'just install' for the mas apps)"
    todo "Accessibility granted to skhd, yabai and Tinycast"
    todo "Tinycast: Caps Lock as Hyper, Shift included, launch at login"
    todo "Tinycast: palette on ⌘Space, clipboard history on Hyper+V"
    todo "logged out and back in after the first bootstrap (keyboard settings)"

    echo
    if (( fails )); then echo "$fails problem(s) found."; exit 1; fi
    echo "No problems found."

# check this machine against its profile (read-only, offline; exit 1 if anything FAILs)
[linux]
[no-exit-message]
doctor:
    #!/usr/bin/env bash
    set -uo pipefail
    fails=0
    ok()   { printf '  ok    %s\n' "$1"; }
    fail() { printf '  FAIL  %s\n        fix: %s\n' "$1" "$2"; fails=$((fails + 1)); }

    profile="$(just _profile)" || exit 1
    src="$(chezmoi source-path)"
    echo "Profile $profile, from $src at $(git -C "$src" rev-parse HEAD)"

    if ! missing="$(just _missing)"; then fail "could not list the Fedora packages" "just _missing"
    elif [[ -z "$missing" ]]; then ok "Fedora packages installed"
    else fail "missing Fedora packages: ${missing//$'\n'/ }" "just install"; fi
    if [[ "$(mise ls --missing --json)" == "{}" ]]; then ok "mise tools installed"
    else fail "missing mise tools" "just sync"; fi
    if ! drift="$(chezmoi status)"; then fail "chezmoi status failed" "chezmoi init, then just diff"
    elif [[ -z "$drift" ]]; then ok "dotfiles applied"
    else fail "dotfiles differ from the repo" "just diff, then just apply"; fi
    if [[ "$(getent passwd "$(id -un)" | cut -d: -f7)" == /usr/bin/zsh ]]; then ok "zsh is the login shell"
    else fail "zsh is not the login shell" "just install, then log in again"; fi
    found=0
    for f in .config/chezmoi/key.txt .config/secrets .config/cgm .ssh/github_ed25519 .ssh/forge_ed25519; do
        [[ ! -e "$HOME/$f" ]] || { found=1; fail "$HOME/$f belongs on the Mac only" "remove it from this machine"; }
    done
    (( found )) || ok "none of the Mac's keys or secrets here"

    echo
    if (( fails )); then echo "$fails problem(s) found."; exit 1; fi
    echo "No problems found."

# converge after editing a manifest or role
sync:
    ansible-playbook {{playbook}}

# report package drift (advisory; converge with `just install`)
packages:
    ansible-playbook {{playbook}} --tags packages

# install the full Brewfile (interactive: casks may prompt for sudo)
[macos]
install: _check-profile-if-chezmoi
    brew bundle install --file={{brewfile}} --verbose

# install the profile's Fedora packages and make zsh your login shell (interactive: sudo)
[linux]
install:
    #!/usr/bin/env bash
    set -euo pipefail
    # Every step looks first, so a machine that is up to date is never asked for sudo.
    # (No cmp: a minimal Fedora has no diffutils.)
    put() { [[ -r "$2" && "$(<"$1")" == "$(<"$2")" ]] || sudo install -m 644 "$1" "$2"; }
    missing="$(just _missing)"
    put ansible/packages/RPM-GPG-KEY-mise /etc/pki/rpm-gpg/RPM-GPG-KEY-mise
    put ansible/packages/mise.repo /etc/yum.repos.d/mise.repo
    if [[ -n "$missing" ]]; then
        mapfile -t pkgs <<<"$missing"
        sudo dnf install -y --setopt=install_weak_deps=False "${pkgs[@]}"
    fi
    me="$(id -un)"
    if [[ "$(getent passwd "$me" | cut -d: -f7)" != /usr/bin/zsh ]]; then
        sudo usermod --shell /usr/bin/zsh "$me"
        echo "zsh is now the login shell of $me; it takes effect at the next login."
    fi

# the profile's Fedora packages that are not installed, one per line
[linux]
_missing:
    #!/usr/bin/env bash
    set -euo pipefail
    profile="$(just _profile)"
    sed 's/#.*//' "ansible/packages/$profile.txt" | xargs -n1 | while read -r pkg; do
        rpm -q --quiet "$pkg" || echo "$pkg"
    done

# this machine's profile (home/.chezmoitemplates/profile)
_profile:
    @chezmoi execute-template --source "{{justfile_directory()}}" '{{{{ includeTemplate "profile" . }}'

# stop unless this machine's profile resolves, for the recipes that change something without going
# through chezmoi or Ansible: a reserved or unknown name stops them, and so does a missing chezmoi
_check-profile:
    @just _profile >/dev/null

# the same for the Mac's installs, except that they run without chezmoi: they are what restores it
_check-profile-if-chezmoi:
    @! command -v chezmoi >/dev/null || just _profile >/dev/null

# install only the # @core subset — a usable machine first (used by bootstrap)
[macos]
install-core: _check-profile-if-chezmoi
    #!/usr/bin/env bash
    set -euo pipefail
    core="$(mktemp)"
    trap 'rm -f "$core"' EXIT
    grep '# @core' {{brewfile}} > "$core"
    brew bundle install --file="$core" --verbose

# cleanup report (feeds prune)
audit:
    ansible-playbook {{playbook}} --check --diff --tags packages
    just prune

# cleanup — report only; `just prune -f` uninstalls + purges caches (interactive)
[macos]
[arg("force", long="force", short="f", value="true")]
prune force="false": _check-profile
    #!/usr/bin/env bash
    set -euo pipefail

    if [[ "{{force}}" == "true" ]]; then
        if ! read -r -p "Type 'prune' to confirm destructive cleanup: " answer </dev/tty; then
            echo "An interactive terminal is required." >&2
            exit 1
        fi

        if [[ "$answer" != "prune" ]]; then
            echo "Cleanup cancelled."
            exit 1
        fi

        brew bundle cleanup --file={{brewfile}} --force
        brew cleanup --prune=all
    else
        ansible-playbook {{playbook}} --tags prune
    fi

# cleanup of mise tool versions no longer in use — report only; `just prune -f` removes them
[linux]
[arg("force", long="force", short="f", value="true")]
prune force="false": _check-profile
    mise prune {{ if force == "true" { "" } else { "--dry-run" } }}

# restart skhd, then Tinycast (its Hyper key must start last for Hyper hotkeys to reach skhd)
[macos]
hotkeys: _check-profile
    #!/usr/bin/env bash
    set -euo pipefail
    skhd --restart-service
    for _ in {1..20}; do
        skhd --status 2>&1 | grep -q 'event tap active' && break
        sleep 0.5
    done
    skhd --status 2>&1 | grep -q 'event tap active' || { echo "skhd's event tap never came up; see skhd --status" >&2; exit 1; }
    osascript -e 'quit app "Tinycast"'
    while pgrep -xq Tinycast; do sleep 0.2; done
    open -a Tinycast
