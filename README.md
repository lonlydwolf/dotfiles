# dotfiles

My reproducible machines — from factory reset to a working Mac, and from a fresh
Fedora Server to the same shell. `bootstrap.sh` installs a usable core and
converges system state. Ansible detects drift and converges, chezmoi applies
dotfiles, brew or dnf + mise install packages. `stow-archive` holds the
pre-chezmoi history.

## Profiles

Every machine has one profile. It decides the packages, the mise tools and which
dotfiles are applied:

| Profile | For | State |
|---|---|---|
| `mac` | my Mac: everything here | built |
| `linux-server` | headless Fedora Server: the shell and its tools, no keys or secrets | built |
| `linux-desktop`, `mac-remote`, `windows-server` | reserved names | not built; choosing one stops at once and changes nothing |

You choose it once, as the argument to `bootstrap.sh`. It is then stored in
`~/.config/chezmoi/chezmoi.toml` (`[data] profile`). macOS defaults to `mac`, so a
Mac that was set up before profiles needs nothing: the next `just sync` stores it.

`home/.chezmoitemplates/profile` is the rule that chezmoi, Ansible and `just`
share; `bootstrap.sh` repeats it because it runs before chezmoi exists. The
differences between profiles live in:

- `home/.chezmoiignore`: which files a profile leaves out. **A new Mac-only file
  must be listed there, or the server gets it too.**
- the `.tmpl` files under `home/`: files that differ in a few lines. Change them
  with `chezmoi edit`; `chezmoi re-add` does not update templates.
- packages and tools: the Brewfile and `home/dot_config/mise/config.toml` (Mac),
  `ansible/packages/linux-server.txt` and
  `home/dot_config/mise/conf.d/linux-server.toml` (server).

## Rebuild the Mac

**1. Restore the age identity first** (from offline backup — recommended, not
required: bootstrap checks it before the slow installs and, if it is missing or
wrong, lets you check again, continue without secrets, or quit):

```sh
mkdir -p ~/.config/chezmoi
cp /path/to/backup/key.txt ~/.config/chezmoi/key.txt
chmod 600 ~/.config/chezmoi/key.txt
```

**2. Bootstrap** — installs the core (shell, terminal, editor, tooling) and
converges the system into a working machine:

```sh
curl -fsSL https://raw.githubusercontent.com/lonlydwolf/dotfiles/main/bootstrap.sh | sh
```

It clones over HTTPS, so no SSH key is needed yet, and ends with `just doctor`
plus the steps still left to do by hand. If you skipped the age key, restore it
later and run `just apply` to bring the secrets back.

**3. Restore the SSH key** — after bootstrap, once `~/.ssh/config` is in place:
copy `~/.ssh/github_ed25519` and its `.pub` from backup, `chmod 600` the private
key, and load it (see [Commit signing](#commit-signing-mac)). Pushes go over SSH.

**4. Install the full set** — sign into the App Store first (for the `mas`
apps), then run the interactive install. This step is interactive because casks
like docker/zoom prompt for your password, which Ansible's non-TTY run can't do:

```sh
just install
```

**5. Log out and back in** — the keyboard settings need a full logout.

If a download fails mid-run, just re-run — bootstrap and `just install` both
pick up where they left off. Afterwards, re-authenticate the tools that never
store credentials here (`gh auth login`, browsers, API keys).

## Set up a Fedora server

For your own account with sudo, not root. Nothing asks for the age key: this
profile has no secrets, no GitHub or signing key and no push access. Git and jj
commit unsigned here.

**1. Clone and check the commit.** Use a clone that only you can write to:

```sh
commit=<the full approved commit id>
sudo dnf install git-core chezmoi
git clone https://github.com/lonlydwolf/dotfiles.git ~/dotfiles
git -C ~/dotfiles checkout --detach "$commit"
git -C ~/dotfiles rev-parse HEAD    # must print the approved id
```

**2. Read what will change.** This writes only the chezmoi config:

```sh
DOTFILES_PROFILE=linux-server chezmoi init --source ~/dotfiles
chezmoi source-path                 # must print ~/dotfiles/home, spelled out
chezmoi diff
```

**3. Apply.** Installs the Fedora packages, mise (from its own signed RPM
repository) and mise's tools, applies the dotfiles, makes zsh your login shell
and ends with `just doctor`:

```sh
DOTFILES_REF="$commit" sh ~/dotfiles/bootstrap.sh linux-server
```

If it stops partway, run the same command again.

**4. Log in again** in a second session before you close this one. The first
start of zsh downloads its plugins. The first start of Neovim asks before it
downloads its own: answer `y` and let it finish, a few minutes in all. A plugin cut off
halfway counts as installed and fails to load; delete its folder under
`~/.local/share/nvim/site/pack/core/opt` and start Neovim again. If zsh ever keeps you out,
`sudo usermod --shell /bin/bash <user>` from another account brings bash back.

Without steps 1 and 2, `curl -fsSL
https://raw.githubusercontent.com/lonlydwolf/dotfiles/main/bootstrap.sh | sh -s -- linux-server`
does the same from the current `main`.

To update later:

```sh
cd ~/dotfiles
git fetch
git checkout --detach <the full approved commit id>
just diff
just install    # new Fedora packages, if any
just sync
```

## Day to day

From the clone (`cd ~/dotfiles`):

```sh
just diff      # what would chezmoi change
just apply     # apply dotfiles
just install   # Mac: the full Brewfile. Server: missing Fedora packages, zsh as login shell (interactive)
just sync      # converge system state; report package drift
just check     # whole-system dry-run
just audit     # package drift, then `just prune`
just prune     # Mac: list undeclared packages. Server: list unused mise tool versions. `-f` removes them
just doctor    # Mac: keys, hotkeys, shortcuts, unpushed work. Server: packages, tools, drift, stray keys (read-only)
```

Mac only: `just hotkeys`, `just install-core`.

Package installs (brew, dnf) run interactively via `just install`; Ansible only
reports their drift and points you here (they need a TTY to prompt for sudo).
Freshness is by hand: `topgrade` for packages, `chezmoi apply
--refresh-externals` for externals like nvim.

On the server `topgrade` covers Fedora packages (mise included), mise's tools and
the zsh plugins, and never reboots. It leaves the Yazi and Neovim plugins alone:
their revisions are pinned in this repo and in nvim-config, which the server
cannot push to. mise's signing key is `ansible/packages/RPM-GPG-KEY-mise`; it
expires on 2028-01-02 and has to be replaced here before that.

## Hotkeys (Mac)

Tinycast launches apps (⌘Space), keeps clipboard history (Hyper+V) and turns
Caps Lock into a Hyper key (⌃⌥⇧⌘); skhd maps Hyper shortcuts to yabai
(`~/.config/skhd/skhdrc`). These need one-time setup by hand after `just install`:

1. **Coming from Raycast, or Hyperkey and Maccy:** turn off Raycast's Hyper Key
   first (Raycast Settings → Advanced → Hyper Key); like Hyperkey, it would
   otherwise fight Tinycast over Caps Lock. Then quit and uninstall whichever
   you have (`brew uninstall --cask raycast`, `brew uninstall --cask hyperkey
   maccy`). If Caps Lock still acts odd, clear the leftover mapping with
   `hidutil property --set '{"UserKeyMapping":[]}'` or reboot, then reopen
   Tinycast.
2. **Spotlight:** System Settings → Keyboard → Keyboard Shortcuts → Spotlight →
   turn off "Show Spotlight search" to free ⌘Space.
3. **Tinycast:** Settings → General → Hyper Key → Caps Lock, with Shift included
   (skhd's `hyper` is all four modifiers). Record ⌘Space for the palette and
   Caps Lock+V (Hyper+V) for clipboard history, turn on launch at login, and
   grant Accessibility.
4. **skhd:** `skhd --start-service`, allow it under System Settings → Privacy &
   Security → Accessibility, then `just hotkeys`. `skhd --status` checks it.
   yabai runs the same way (`yabai --start-service`).
   Tinycast has to be started after skhd: whichever starts last sees keys
   first, and skhd only matches Hyper once Tinycast has added it. `just
   hotkeys` restarts skhd and then Tinycast; run it again whenever skhd
   restarts on its own (e.g. a `brew upgrade` of skhd-zig) and Hyper hotkeys
   stop working.
5. **Desktops:** System Settings → Keyboard → Keyboard Shortcuts → Mission
   Control → set "Switch to Desktop 1"–"5" to ⌥⌘1–⌥⌘5 (not set by this repo).
   skhd adds ⌥⌘6 for the space after them, usually a full-screen app.

## Secrets (Mac)

Small secrets live here age-encrypted (`encrypted_*.age`); the age key and the
SSH key stay on offline backup and are restored by hand (steps 1 and 3);
everything else is re-authenticated on rebuild — nothing sensitive is ever
committed. Without the age key, chezmoi skips the encrypted files listed in
`home/.chezmoiignore`, so add any new one there too.

## Commit signing (Mac)

Git automatically signs new commits with SSH. Jujutsu signs commits authored
by the configured user as they are created or modified (`signing.behavior =
"own"`), without waiting for a push. Both use `~/.ssh/github_ed25519.pub`
through the macOS SSH agent and verify against `~/.config/git/allowed_signers`.
The expected key fingerprint is
`SHA256:XA4Gi8DOAuoaOAvbQx7Ofpu9aIveNDhoaS/EiKv1Cc4`.

On a rebuilt machine, restore the existing SSH key pair from backup, then load
it into the macOS agent (interactive once if its passphrase is needed):

```sh
/usr/bin/ssh-add --apple-use-keychain ~/.ssh/github_ed25519
ssh-add -l
```

T3-Code and other coding agents inherit the global Git/jj settings; no shell
alias or signing flag is required. Their process environment must expose the
loaded agent through `SSH_AUTH_SOCK`. If it is missing, launch the app from a
shell with the macOS agent socket exported (restart an already running app):

```sh
export SSH_AUTH_SOCK="$(launchctl getenv SSH_AUTH_SOCK)"
```

The public-key path deliberately requires the agent, so unattended commits do
not prompt for the private key's passphrase. Agent sandboxes must allow access
to that socket. Repository settings or explicit `--no-gpg-sign`/jj signing
overrides can still disable these defaults.

For GitHub's Verified badge, add this same public key to the account as a
**Signing Key**, even if it is already registered for authentication, and
ensure `contact@ahmadmollaei.dev` is a verified account email. Local signature
verification does not require GitHub registration.
