# Dotfiles

Personal macOS dev environment — **zsh + Ghostty + Neovim**, managed with
[dotter](https://github.com/SuperCuber/dotter). Canonical location:
`~/Projects/dotfiles`.

## Layout

| Dir | Deploys to | What |
|-----|-----------|------|
| `zsh/` | `~/.zshenv`, `~/.config/zsh/` | Shell: env, PATH, plugins, aliases, vi-mode |
| `starship/` | `~/.config/starship.toml` | Prompt (Catppuccin Frappé) |
| `ghostty/` | `~/.config/ghostty/config` | Terminal |
| `nvim/` | `~/.config/nvim/` | Neovim (0.11+, native LSP) |
| `git/` | `~/.gitconfig`, `~/.config/git/ignore` | Git config + global ignore |
| `tmux/` | `~/.config/tmux/tmux.conf` | tmux |
| `claude/` | `~/.claude/settings.json`, `~/.claude/CLAUDE.md` | Claude Code settings + global memory |
| `opencode/` | `~/.config/opencode/opencode.jsonc`, `instructions.md` | opencode config (DeepSeek, YOLO permissions) |
| `launchd/` | `~/Library/LaunchAgents/` | Launch agents (keep-awake, sshd) |
| `scripts/` | — | Helper scripts (run from repo, not deployed) — `setup-mac.sh` for new machines |
| `Brewfile` | — | All Homebrew packages/casks |
| `tailscale/` | — | Tailnet policy (`policy.hujson`), applied by GitHub Actions, not deployed |

`vial/` holds the [Vial](https://get.vial.today) keymap backup for the Corne
keyboard (`corne-choc.vil`) — versioned here, not deployed by dotter.

## Fresh install

```sh
# 1. Homebrew, then all packages
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
brew bundle --file ~/Projects/dotfiles/Brewfile

# 2. Deploy dotfiles
cd ~/Projects/dotfiles
cp .dotter/local-example.toml .dotter/local.toml   # trim packages per-machine
dotter deploy

# 3. Make zsh the login shell
chsh -s /bin/zsh
```

Open a new terminal — antidote clones the zsh plugins on first launch.

## Setup (new machine)

One script does the full machine bring-up — idempotent, run it any time:

```sh
~/Projects/dotfiles/scripts/setup-mac.sh          # full: brew bundle, dotter deploy, launchd, SSH
~/Projects/dotfiles/scripts/setup-mac.sh --check  # verify only, changes nothing
```

`--check` reports each subsystem (launch agents, SSH, Tailscale, Mosh). The full run prompts for sudo once (only needed for the SSH step —
Remote Login can't be enabled by an agent).

## Headless Mac (always-on server)

For a Mac that must come back by itself after a restart or power cut (the
Mini): FileVault off, auto-login, screen locked right after login, power-on
after a power cut. Trade-off: whoever holds the Mac can read its disk.

```sh
~/Projects/dotfiles/scripts/headless-mac.sh              # show state, changes nothing
~/Projects/dotfiles/scripts/headless-mac.sh --dry-run    # print what apply would run
~/Projects/dotfiles/scripts/headless-mac.sh apply --reboot
```

Works over SSH; fdesetup/sysadminctl prompt for the login password.

## Launch agents

launchd plists **cannot expand `~` or `$HOME`** — they need absolute paths.
To keep this repo machine-agnostic (same checkout on any Mac, any username),
machine-specific plists live in `launchd/` as `*.plist.tmpl` templates with a
`__HOME__` placeholder. `scripts/install-launch-agents.sh` generates the real
plists into `~/Library/LaunchAgents/` and (re)loads them:

- `com.jirathip.caffeinate` — no user paths, plain `.plist` (symlinked via dotter)

`setup-mac.sh` runs this installer on every bring-up.

Manual reload (needs a user terminal — the gateway blocks launchctl from
inside itself):

```sh
~/Projects/dotfiles/scripts/install-launch-agents.sh        # generate + reload all
~/Projects/dotfiles/scripts/install-launch-agents.sh --dry-run  # preview only
```

| Agent | Purpose |
|---|---|
| `com.jirathip.caffeinate` | runs `caffeinate -imsu` from login — no idle sleep while plugged in (the display may sleep) |

Verify: `launchctl list | grep jirathip`.

Notes: closing the lid still sleeps a MacBook unless it's in clamshell mode
with power + display; on battery, macOS may sleep anyway.

## Agent runtime: drover + shed

Agent lanes run under drover (fleet tool) on the shed runtime; drover's own
launch agents (`dev.drover.*`, `dev.shed.serve`) are installed by drover, not
this repo. Herdr, Hermes and Orca are retired.

### External NVMe on the Mac mini (build caches only)

An external NVMe once hung after hours to days of drover builds: every
`open()` on `/Volumes/NVMe` blocked, lanes and `drover tick` froze, and it
could not be ejected remotely. A process blocked on a dead disk cannot be
killed. Likely causes, most likely first: the enclosure overheating or its
USB bridge chip locking up under cargo's nonstop small-file writes; disk
sleep the bridge never wakes from; Spotlight or Time Machine indexing
millions of build files.

If one goes back in:

- Put only rebuildable data on it: the CI cache
  (`~/.local/state/drover/pipelines/cache`) and lane build folders
  (`<root>/.build`). Never worktrees or drover's state, so a hang costs
  rebuilds, not work.
- Turn off disk sleep and indexing, and leave it out of Time Machine:

  ```sh
  sudo pmset -a disksleep 0
  sudo mdutil -i off /Volumes/NVMe
  ```

- Prefer a Thunderbolt enclosure with a heatsink over a plain USB-C one.
- If it hangs anyway: drop it from `[hosts.mini] roots` in drover's
  fleet.toml so new lanes go to the internal disk, then force-unmount or
  replug at the machine.

Disk use on the internal disk is capped by drover itself (drover#2329: CI
cache budget; drover#2337: one shared build cache for lanes and CI).

## Remote shell from iPhone (Moshi)

[Moshi](https://getmoshi.app) — iOS terminal over SSH/MOSH, from anywhere.

Prereqs (all in this repo except two macOS settings):

1. **Tailscale** — `brew "tailscale"` (CLI `tailscaled` variant) in Brewfile; Mac + iPhone on
   the same tailnet. Never the GUI cask/app: it conflicts with the CLI and the App Store
   variant cannot run `tailscale serve`, which drover's page depends on.
   Get the Mac's tailnet address: `tailscale ip -4` (or MagicDNS name from
   `tailscale status`).
2. **Remote Login (SSH)** — custom `com.jirathip.sshd` LaunchDaemon
   (`launchd/com.jirathip.sshd.plist`): disables Apple's `com.openssh.sshd`
   and runs `sshd -D` directly — Apple's `sshd-keygen-wrapper` exits 255 on
   macOS 26.5, so the stock path breaks. Host keys from the default setup
   are reused, no keygen needed. Installed by `setup-mac.sh` step 4; the
   sudo part can't be scripted by an agent (one-time manual approval).
3. **Mosh server** — `brew "mosh"` in Brewfile.

Phone connection (Moshi):

- Host: Mac's tailnet IP (`100.x.x.x`, e.g. `100.67.222.5`) or MagicDNS name
- User: `jirathip`
- Protocol: Mosh (SSH fallback)

Note: tailnet IPs are stable per device but re-run `tailscale ip -4` if the
Mac changes identity. New machine: run `scripts/setup-mac.sh` (covers brew
bundle, dotter deploy, launchd bootstrap, Remote Login).

## Shell

zsh with [antidote](https://github.com/mattmc3/antidote) (plugins in
`zsh/.zsh_plugins.txt`, statically bundled for fast startup):

- `zsh-autosuggestions`, `zsh-syntax-highlighting`, `fzf-tab`, `zsh-completions`
- Prompt: [starship](https://starship.rs) · dir jumping: [zoxide](https://github.com/ajeetdsouza/zoxide) (`z`)
- Built-in vi mode with cursor-shape switching
- fzf on `Ctrl-R` (history), `Ctrl-T` (files), `Alt-C` (cd)
- Aliases: `ls`→eza, `cat`→bat, `lg`→lazygit, `v`/`vi`/`vim`→`nvim .`

## Neovim

Requires Neovim 0.11+. Plugins via [lazy.nvim](https://github.com/folke/lazy.nvim)
(pinned in `nvim/lazy-lock.json`); native LSP configured under `nvim/lsp/` and
enabled in `nvim/lua/lsp-init.lua`. Nerd Font required — `font-hack-nerd-font`
is in the Brewfile.

**Languages** (LSP + treesitter + format-on-save):

| Lang | LSP | Formatter |
|------|-----|-----------|
| TypeScript/JS | `typescript-language-server` | prettier |
| Swift / iOS | `sourcekit-lsp` (via `xcrun`, needs Xcode) | swift-format |
| Python | `pyright` + `ruff` | ruff |
| Lua | `lua-language-server` | stylua |

Treesitter uses the `master` branch (full highlight + indent + incremental
selection). Most parsers install automatically; **Swift needs a one-time build**
because its grammar must be generated and Neovim's ABI 15 is newer than master's
auto-generator supports:

```sh
nvim/scripts/build-swift-parser.sh   # needs the tree-sitter CLI + a C compiler
```

LSP keymaps (buffer-local on attach): `gd` definition, `gD` declaration, `gi`
implementation, `gy` type def, `K` hover, `<leader>rn` rename, `<leader>ca` code
action, `<leader>d` diagnostics float, `[d`/`]d` navigate, `<leader>th` toggle
inlay hints, `<leader>m` format.

## tmux

```sh
git clone https://github.com/tmux-plugins/tpm ~/.tmux/plugins/tpm
tmux source ~/.config/tmux/tmux.conf   # then prefix + I to install plugins
```

## Tailscale policy

The tailnet policy (access rules, Tailscale SSH, Funnel) lives in
`tailscale/policy.hujson`. Edit it here, never in the admin console: a merge to
`main` overwrites the console.

- A pull request that changes it runs the policy's tests (`.github/workflows/tailscale.yml`).
- A push to `main` applies it to the tailnet.
- The workflow signs in with a Tailscale federated identity (GitHub's OIDC token),
  so no Tailscale key is stored. Repo secrets: `TS_OAUTH_ID` and `TS_AUDIENCE`
  (the identity's client ID and audience) and `TS_TAILNET` (`jirathip-k.github`).

## Managing dotfiles

- Edit files under `~/Projects/dotfiles`; they're symlinked, so changes are live.
- `dotter deploy` after adding a new file mapping in `.dotter/global.toml`.
- `brew bundle dump --file Brewfile --force` to refresh the package list.
