# Project: Dotfiles Modernization and Hardening

## Architecture

The repository manages personal dotfiles across shell, editor, multiplexer, version control, security, CI governance, and OS environments.

- **Load Order & Data Flow**:
  - `bootstrap.sh`: Symlinks all `*.symlink` files into `$HOME/.<name>` and establishes directory permissions (`0700` for `~/.ssh`, `~/.saves`, `~/.emacs.d/auto-saves`, `0600` for `~/.ssh/config`).
  - Shell Environment: Login shells execute `~/.bash_profile` -> `~/.profile` -> `~/.bashrc`. Interactive shells execute `~/.bashrc` -> `platform/${UNAME}.sh` -> `bashrc.d/*.sh` alphabetically (`aliases`, `bash`, `colors`, `completion`, `history`, `less`, `prompt`, `python`).
  - Emacs: Bootstrapped via `early-init.el` (GC tuning, UI inhibition) -> `emacs.symlink` (`~/.emacs`) -> `load.d/security-config.el` -> `config/0package-config.el` (built-in `use-package` and `projectile`) -> `load.d/*.el` alphabetically (including `python-config.el` with `eglot` for Python `ruff server` and `ui-config.el` with `treesit` remappings).
  - SSH: Hardened `ssh/config` enforces key isolation, `IdentitiesOnly yes`, `ForwardAgent no`, `ForwardX11 no`, `PasswordAuthentication no`, `HashKnownHosts yes`, and ed25519 keys (`0600`/`0700`).
  - Git: `gitconfig.symlink` configures atomic signed pushes, `zdiff3` conflicts, and histogram diffs.

## Feature Inventory

- F1: Emacs Lisp Syntax Validation (`test/tier1_static.sh` parses all tracked `.el` and `emacs.symlink` files) | M1 | Done
- F2: Script Sanitization & Format String Fix (`bootstrap.sh` `printf` format strings and variable quoting) | M1 | Done
- F3: SSH Directory Permissions and Key Security Enforcements (`0700`/`0600` permissions and host isolation) | M1 | Done
- F4: Emacs 29+ Built-in `use-package` & Offline-Safe Startup (`0package-config.el` `require 'use-package'`, `projectile` project management) | M2 | Done
- F5: Emacs Early-Init GC & Native-Comp Optimization (`early-init.el` GC threshold restoration) | M2 | Done
- F6: Emacs Security Load Ordering (`security-config.el` evaluated before package setup; Monokai theme loaded when available) | M2 | Done
- F7: Emacs Python LSP & Tree-sitter Integration (`eglot` for Python via `ruff server`, `pipenv`, and `treesit` `major-mode-remap-alist`) | M2 | Done
- F8: Bash Lazy Completion Loader (`completion.sh` `complete -D` lazy-loading system completion) | M3 | Done
- F9: Bash Prompt Precmd Integration (`prompt.sh` `declare -F` and `PROMPT_COMMAND` git status) | M3 | Done
- F10: Bash ANSI-C Quoting for `less.sh` (`less.sh` `$'\e[...'` escaping) | M3 | Done
- F11: Linuxbrew Mtime Caching in `platform/Linux.sh` (shellenv caching parity with `Darwin.sh`) | M3 | Done
- F12: Extglob Parameter Expansion in `bin/git-clean.sh` (pure bash branch trimming) | M3 | Done
- F13: Tmux TrueColor, Status Line, and System Clipboard Cascade Maintenance | M3 | Done
- F14: Git Config Cross-Platform Compatibility and Key Signing Configuration | M3 | Done
- F15: 5-Tier + Security Test Harness (`test/test_dotfiles.sh`, isolated repo sandboxes, fail-closed CI mode, `test/security_harness.sh`) | Security Hardening | Done
- F16: CI & Repository Governance Hardening (SHA-pinned Actions, least-privilege permissions, `security-lint` + matrix `test`, `CODEOWNERS`, `SECURITY.md`, Dependabot cooldown, `.pre-commit-config.yaml`) | Security Hardening | Done

## Interface Contracts

- Shell Environment -> Prompt: `_run_precmd_functions` updates `__git_prompt_str` in the parent shell; `PS1` consumes `${__git_prompt_str}`.
- Shell Environment -> Lazy Completion: `complete -D -F _lazy_bash_completion` intercepts the first completion request, sources system `bash_completion`, binds `g`, and returns `124` for readline retry.
- Emacs -> Init sequence: `early-init.el` raises `gc-cons-threshold` to `most-positive-fixnum` and restores it to `800000` via `emacs-startup-hook`; `emacs.symlink` loads `security-config.el` before `0package-config.el`.
- Bootstrap -> Permissions: Enforces `chmod 700 ~/.ssh ~/.saves ~/.emacs.d/auto-saves` and `chmod 600 ~/.ssh/config`.
- Test Harness -> Isolation: Tiers 3, 4, and 5 copy the repository into `$SANDBOX_REPO` inside `$SANDBOX_HOME` with stubbed `sudo`/`defaults` and verify zero mutations to `$PROJECT_ROOT`.

## Code Layout

- `.github/`, `SECURITY.md`, `.pre-commit-config.yaml`: CI workflows, Dependabot policy, code ownership, security reporting policy, and local pre-commit checks.
- `test/`: 5-tier validation suite (`tier1_static.sh` through `tier5_adversarial.sh`), auto-discovered security regression suites (`security_*.sh`), shared helpers, and master CLI runner (`test_dotfiles.sh`).
- `bootstrap.sh`, `os/`, `bin/`: Installation entrypoint, platform installers, and CLI utilities.
- `bash/`, `tmux/`, `git/`, `ssh/`, `python/`, `misc/`, `vi/`: Topical shell and CLI configurations.
- `emacs/`: Emacs 29/30 early-init, package/Projectile loader, and modular `load.d/` configs.
