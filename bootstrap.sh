#!/bin/sh
# Cold start, Mac:    curl -fsSL https://raw.githubusercontent.com/lonlydwolf/dotfiles/main/bootstrap.sh | sh
# Cold start, Fedora: clone the repo, check the commit, then: sh bootstrap.sh linux-server
#
# The argument (or DOTFILES_PROFILE) names the machine profile. A Mac defaults to `mac`; after the
# first run the choice is stored in the chezmoi config.
#   DOTFILES_DIR  where the clone is or goes  (default: chezmoi's current source, else ~/dotfiles)
#   DOTFILES_REF  commit the clone must be at (default: whatever is checked out, main if cloned here)
# Everything runs from main(), called on the last line: a truncated download runs nothing.
set -eu

REPO_URL="https://github.com/lonlydwolf/dotfiles.git"  # public; pushes rewrite to SSH (git config)
IDENTITY="$HOME/.config/chezmoi/key.txt"
CONFIG="$HOME/.config/chezmoi/chezmoi.toml"

die() {
    echo "ERROR: $*" >&2
    exit 1
}

# The value of `$1 = "..."` in the generated chezmoi config, empty if there is none yet.
stored() {
    [ ! -f "$CONFIG" ] || sed -n "s/^[[:space:]]*$1 = \"\(.*\)\"\$/\1/p" "$CONFIG"
}

# Sets and exports DOTFILES_PROFILE, or stops. Runs before anything is changed or asked.
# Same rules as home/.chezmoitemplates/profile, which chezmoi, Ansible and just go by.
choose_profile() {
    asked="${1:-${DOTFILES_PROFILE:-}}"
    have="$(stored profile)"
    profile="${asked:-$have}"
    [ -n "$profile" ] || [ "$os" != Darwin ] || profile=mac
    case "$profile" in
    mac) want=Darwin ;;
    linux-server) want=Linux ;;
    linux-desktop | mac-remote | windows-server) die "profile '$profile' is not built yet; nothing was changed" ;;
    '') die "choose a profile: sh bootstrap.sh linux-server" ;;
    *) die "unknown profile '$profile' (built: mac, linux-server)" ;;
    esac
    [ "$os" = "$want" ] || die "profile '$profile' does not fit this OS ($os)"
    [ -z "$have" ] || [ "$have" = "$profile" ] ||
        die "this machine already has profile '$have', not '$profile'; to switch, edit $CONFIG"
    export DOTFILES_PROFILE="$profile"
}

# Succeeds (with one line naming the public key) if $IDENTITY is the repo's age key
# with mode 600; otherwise says what is wrong and how to fix it. Never prints the key.
check_age_key() {
    want="$(sed -n 's/^[[:space:]]*recipient[[:space:]]*=[[:space:]]*"\(age1[0-9a-z]*\)".*/\1/p' \
        "$REPO_DIR/home/.chezmoi.toml.tmpl")"
    [ -n "$want" ] || die "no age recipient found in $REPO_DIR/home/.chezmoi.toml.tmpl"
    restore="cp /path/to/backup/key.txt $IDENTITY && chmod 600 $IDENTITY"
    if [ ! -e "$IDENTITY" ]; then
        echo "age key: missing at $IDENTITY" >&2
        echo "  fix: mkdir -p ${IDENTITY%/*} && $restore" >&2
        return 1
    fi
    command -v age-keygen >/dev/null 2>&1 || die "age-keygen not found, cannot check the age key; install age and re-run"
    have="$(age-keygen -y "$IDENTITY" 2>/dev/null)" || have=""
    if [ -z "$have" ]; then
        echo "age key: $IDENTITY is not a readable age identity" >&2
        echo "  fix: $restore" >&2
        return 1
    fi
    if [ "$have" != "$want" ]; then
        echo "age key: wrong key at $IDENTITY (public key $have, repo expects $want)" >&2
        echo "  fix: $restore" >&2
        return 1
    fi
    mode="$(stat -L -c %a "$IDENTITY" 2>/dev/null || stat -L -f %Lp "$IDENTITY")"  # GNU, then BSD
    if [ "$mode" != 600 ]; then
        echo "age key: $IDENTITY has mode $mode, must be 600" >&2
        echo "  fix: chmod 600 $IDENTITY" >&2
        return 1
    fi
    echo "age key OK ($have)"
}

# The one gate: runs before the slow installs, silent apart from one line when the key is right.
age_gate() {
    while ! check_age_key; do
        # Prompts read /dev/tty: under curl | sh, stdin is the script itself.
        (exec </dev/tty) 2>/dev/null ||
            die "the age key needs attention and there is no terminal to ask; fix it as above and re-run"
        printf '[Enter] check again   [s] continue without secrets   [q] quit\n> ' >/dev/tty
        read -r answer </dev/tty || answer=q  # EOF quits rather than looping
        case "$answer" in
        s | S)
            continue_without_secrets
            return 0
            ;;
        q | Q) die "stopped at the age key check; re-run bootstrap once it is fixed" ;;
        esac  # anything else, including Enter: check again
    done
}

# chezmoi skips the encrypted targets while $IDENTITY does not exist (home/.chezmoiignore).
# A wrong or unsafe key would make every apply fail on them, so it is moved aside, never deleted.
continue_without_secrets() {
    if [ -e "$IDENTITY" ]; then
        # mktemp picks an unused name, so an earlier set-aside key is never overwritten.
        aside="$(mktemp "$IDENTITY.rejected-$(date +%Y%m%d-%H%M%S)-XXXXXX")"
        mv -f "$IDENTITY" "$aside"
        chmod 600 "$aside"  # it may still be a private key
        echo "Moved the rejected key to $aside so chezmoi skips the secrets; delete it once you no longer need it."
    fi
    echo "Continuing without secrets. Later: put the right key at $IDENTITY (chmod 600), then 'just apply'."
}

main() {
    os="$(uname -s)"
    choose_profile "$@"
    source_dir="$(stored sourceDir)"
    REPO_DIR="${DOTFILES_DIR:-${source_dir:-$HOME/dotfiles}}"
    [ "${source_dir:-$REPO_DIR}" = "$REPO_DIR" ] ||
        die "chezmoi already uses the clone at $source_dir, not $REPO_DIR; to move it, edit $CONFIG"

    if [ "$DOTFILES_PROFILE" = linux-server ]; then
        # shellcheck source=/dev/null
        [ "$(. /etc/os-release && echo "$ID")" = fedora ] || die "linux-server is built for Fedora only"
        [ "$(id -u)" != 0 ] || die "run bootstrap as your own user, not as root; it calls sudo itself"
    fi

    # Cache sudo up front: the Homebrew install below runs NONINTERACTIVE and fails without it.
    echo "Bootstrap needs sudo for system installs; enter your password if asked."
    sudo -v || die "sudo failed — run bootstrap from a terminal as an admin user"

    case "$os" in
    Darwin)
        if ! xcode-select -p >/dev/null 2>&1; then
            xcode-select --install
            echo "Waiting for Xcode Command Line Tools..."
            until xcode-select -p >/dev/null 2>&1; do sleep 5; done  # installer is async
        fi
        # Homebrew refuses until the Xcode license is accepted; needs sudo (no-op if already agreed).
        # Also refreshes the sudo timestamp, which may have expired during the CLT wait.
        echo "Accepting the Xcode license (may prompt for your password)…"
        sudo xcodebuild -license accept 2>/dev/null || true
        if ! command -v brew >/dev/null 2>&1; then
            NONINTERACTIVE=1 /bin/bash -c \
              "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
        fi
        eval "$(/opt/homebrew/bin/brew shellenv)"  # brew not on PATH yet
        command -v ansible-playbook >/dev/null 2>&1 || brew install ansible
        command -v chezmoi          >/dev/null 2>&1 || brew install chezmoi
        command -v age-keygen       >/dev/null 2>&1 || brew install age  # for the age key check
        command -v just             >/dev/null 2>&1 || brew install just
        ;;
    Linux)
        # Only what the repo itself runs on; `just install` below brings the profile's packages.
        # The collection is an RPM here: a server needs nothing from Ansible Galaxy.
        set -- git-core chezmoi ansible-core just ansible-collection-community-general
        rpm -q --quiet "$@" || sudo dnf install -y --setopt=install_weak_deps=False "$@"
        ;;
    esac

    # .git, not just the directory: an interrupted or stray ~/dotfiles is not a clone.
    # -e, because .git is a file in a linked worktree.
    if [ ! -e "$REPO_DIR/.git" ]; then
        git clone "$REPO_URL" "$REPO_DIR"  # single clone; chezmoi reuses it
        [ -z "${DOTFILES_REF:-}" ] || git -C "$REPO_DIR" checkout --quiet --detach "$DOTFILES_REF"
    fi
    cd "$REPO_DIR"
    if [ -n "${DOTFILES_REF:-}" ]; then
        # An existing clone is never moved to another commit behind its owner's back. Both lookups
        # must succeed: where Git refuses the clone, two empty answers would look like a match.
        at="$(git rev-parse --verify HEAD)" && ref="$(git rev-parse --verify --quiet "$DOTFILES_REF^{commit}")" &&
            [ "$at" = "$ref" ] ||
            die "$REPO_DIR is not at $DOTFILES_REF; check that commit out there and re-run"
    fi

    if [ "$DOTFILES_PROFILE" = linux-server ]; then
        just install
        ansible-playbook ansible/site.yml
        printf '\nState of this machine (just doctor):\n'
        just doctor
        printf '\nReady. Log out and back in to get zsh.\n'
        return
    fi

    # chezmoi and the repo are in place, the slow installs are not: check the key now.
    age_gate

    # Interactive install of the # @core subset -> a usable machine before the slow rest.
    just install-core

    ansible-galaxy collection install -r ansible/requirements.yml  # cold core lacks community.general
    ansible-playbook ansible/site.yml

    printf '\nWhat is still open (just doctor):\n'
    just doctor || true  # reports, never fails the bootstrap

    printf '\nCore ready. Left to do by hand:\n'
    [ -e "$IDENTITY" ] ||
        echo "  - restore the age key to $IDENTITY (chmod 600), then 'just apply' for the secrets"
    cat <<'EOF'
  - restore ~/.ssh/github_ed25519 and .pub from backup (chmod 600), then
    /usr/bin/ssh-add --apple-use-keychain ~/.ssh/github_ed25519
  - sign into the App Store, then 'just install' for the full set
  - hotkey setup from the README (Accessibility, Tinycast, 'just hotkeys')
  - log out and back in
Run 'just doctor' any time to see what is still open.
EOF
}

main "$@"
