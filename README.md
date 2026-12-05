# Dotfiles (2026 Modern Edition)

A high-performance, modular, cross-platform configuration suite for Linux and macOS (Darwin), engineered for modern terminal workflows, hardened security, and lightning-fast execution.

______________________________________________________________________

## Key Highlights & Architecture

### 1. Tmux TrueColor & Modern Multiplexing

- **Full 24-bit TrueColor Support**: Configured for `tmux-256color` with terminal capability overrides (`Tc` and `RGB`) for accurate color reproduction across modern terminal emulators.
- **Ergonomic Bindings & Navigation**: Streamlined pane splits, vi-style navigation, automated window renumbering, and clean status bar integration.
- **Directory Structure**: Dedicated `tmux/` topical directory hosting `tmux.conf.symlink` -> `~/.tmux.conf`.

### 2. Bash 5 Zero-Fork Caching & Modern Toolchain

- **Zero-Fork Prompt Execution**: Refactored prompt handling in `prompt.sh` utilizing `_run_precmd_functions` and `declare -F` to render dynamic Git prompt state with 0 subshell forks.
- **Dynamic Lazy Completion**: Sourced on-demand using `complete -D` to eliminate shell startup overhead.
- **Dynamic CLI Tooling**: Automated aliases for modern Rust CLI replacements (`eza`/`lsd` for `ls`/`tree`, `bat`/`batcat` for `cat`/`preview`) with graceful fallbacks.
- **Advanced Shell Options**: Enabled `globstar` for recursive pattern matching, automatic window size adjustments (`checkwinsize`), and hardened grep defaults.

### 3. Emacs 29/30 Eglot, Tree-sitter & Built-in use-package

- **Early-Init GC Acceleration**: Configured `early-init.el` to raise `gc-cons-threshold` during startup to `most-positive-fixnum` (restored to 800kB on `emacs-startup-hook`) and defer `file-name-handler-alist` during initialization.
- **Native Language Server Protocol (Eglot)**: Built-in `eglot` configured for Python (`python-mode` and `python-ts-mode`) using `ruff server`.
- **Tree-sitter Grammar Integration**: Dynamic `major-mode-remap-alist` remappings activate `*-ts-mode` variants (`python-ts-mode`, `bash-ts-mode`, `json-ts-mode`, `yaml-ts-mode`, `c-ts-mode`, `toml-ts-mode`) when the corresponding grammar is installed.
- **Project & Python Tooling**: Projectile (`C-c p`) for project management, `pipenv` (`pipenv-mode`) for virtualenv integration, and `bin/epylint.sh` multi-tier Python linter fallback (`ruff` -> `epylint` -> `pylint`).

### 4. SSH Physical Isolation & Hardened Defaults

- **Identity Isolation**: Dedicated Ed25519 cryptographic keys partitioned per infrastructure role:
  - `~/.ssh/github` for GitHub and Git hosting services.
  - `~/.ssh/google_compute_engine` for Google Cloud Platform / GCE hosts.
  - Domain-specific host mappings for personal infrastructure (`*.m3drano.ch`).
- **Hardened Global Policies**: Agent forwarding and X11 forwarding disabled by default (`ForwardAgent no`, `ForwardX11 no`), `IdentitiesOnly yes`, `PasswordAuthentication no`, `HashKnownHosts yes`, strict host-key verification (`StrictHostKeyChecking ask`), socket multiplexing (`ControlMaster auto`, `ControlPersist 600`), and enforced `0700`/`0600` directory and file permissions.

### 5. Multi-Tier Automated Test Suite, Security Harness & CI

- **5-Tier + Security Test Framework**: Unified runner at `test/test_dotfiles.sh` providing fail-closed testing across:
  - **Tier 1 (Static & Syntax)**: `bash -n`, `shellcheck -S error`, Emacs Lisp sexp parsing, `ssh -F ssh/config -G` directive verification, Python/Git/Perl config syntax checks, symlink mapping, executable bit verification, and fail-closed `printf` safety linting.
  - **Tier 2 (Unit & Isolation)**: Path helper algorithms, isolated alias cascades, `git-clean.sh` branch safety logic, isolated `epylint.sh` cascade checks, and `link_file` idempotency.
  - **Tier 3 (Integration & Sandbox E2E)**: Bootstrap inside a copied repository sandbox (`$SANDBOX_REPO` + `$SANDBOX_HOME`) with zero host or live-repository mutation, idempotent consecutive runs, interactive Bash, batch Emacs, isolated `tmux -S`, and strict `0700`/`0600` SSH permission checks.
  - **Tier 4 (Performance & Benchmarks)**: Interactive Bash startup latency (\<40ms local target, \<150ms CI budget), interactive `.bashrc` sourcing verification, and batch Emacs startup latency (\<800ms Linux / \<1500ms macOS CI budget).
  - **Tier 5 (Adversarial Stress & Edge Cases)**: 500x prompt render stress tests, lazy completion loader stress, `git-clean.sh` edge-case fuzzing, and `dedup_path` glob-metacharacter protection.
  - **Security Suites (`test/security_*.sh`)**: Auto-discovered regression guardrails covering CLI fail-closed semantics, exit-code capture, sandbox isolation, CI workflow pinning/permissions, and secret/internal-domain scanning.
- **Hardened GitHub Actions CI**: Least-privilege `security-lint` (`ubuntu-24.04`) and `test` matrix (`ubuntu-24.04`, `macos-15`) with SHA-pinned actions, `persist-credentials: false`, strict zero-skip CI mode (`CI=true`), clean working-tree assertions, Dependabot cooldown/grouping, `CODEOWNERS`, `SECURITY.md`, and `.pre-commit-config.yaml`.

______________________________________________________________________

## Repository Organization

The repository follows a topical modular pattern:

```text
dotfiles/
├── .github/                    # Continuous Integration & Governance
│   ├── CODEOWNERS              # Ownership for security-critical paths
│   ├── dependabot.yml          # Weekly Dependabot updates with 7-day cooldown
│   └── workflows/ci.yml        # Least-privilege security-lint & Linux/macOS test matrix
├── .pre-commit-config.yaml     # Local pre-commit hooks (bash -n, shellcheck, secret/conflict checks)
├── SECURITY.md                 # Vulnerability reporting policy and security scope
├── bash/                       # Bash configuration, aliases, completions
│   ├── bashrc.d.symlink/       # Modular shell scripts (aliases, completion, prompt, etc.)
│   ├── bashrc.symlink          # Sourced by interactive shells (~/.bashrc)
│   ├── bash_profile.symlink    # Login shell entrypoint (~/.bash_profile)
│   ├── dir_colors.symlink      # LS_COLORS color database (~/.dir_colors)
│   └── inputrc.symlink         # Readline keybindings (~/.inputrc)
├── bin/                        # Custom developer executables prepended to PATH
│   ├── epylint.sh              # Python linting wrapper (Ruff -> epylint -> pylint)
│   └── git-clean.sh            # Safe Git branch cleaner
├── emacs/                      # Emacs 29/30 configuration
│   ├── emacs.d.symlink/        # Modular Emacs configuration directory (~/.emacs.d)
│   │   ├── early-init.el       # Startup GC & frame accelerator
│   │   ├── config/             # Package and Projectile configuration
│   │   └── load.d/             # Modular topic configurations (security, python/eglot, ui, etc.)
│   └── emacs.symlink           # Early init / loader (~/.emacs)
├── git/                        # Git global configuration and ignore lists
│   ├── gitconfig.symlink       # Global Git configuration (~/.gitconfig)
│   └── gitignore_global.symlink# Global ignore patterns (~/.gitignore_global)
├── misc/                       # Miscellaneous application settings
│   ├── hushlogin.symlink       # Suppress login banner (~/.hushlogin)
│   └── latexmkrc.symlink       # Cross-platform LaTeXmk build rules (~/.latexmkrc)
├── os/                         # OS-specific bootstrap routines
│   ├── Darwin/                 # macOS defaults and packages
│   └── Linux/                  # Linux package and system configuration
├── python/                     # Python environment settings
│   ├── pdbrc.symlink           # PDB debugger enhancements (~/.pdbrc)
│   └── pythonrc.symlink        # Interactive Python shell configuration (~/.pythonrc)
├── ssh/                        # Hardened SSH configurations and key generators
│   ├── config                  # Master SSH client configuration
│   └── install.sh              # Automated keypair initialization
├── test/                       # Multi-Tier Automated Test & Security Framework
│   ├── test_dotfiles.sh        # Unified master test runner CLI
│   ├── test_helpers.sh         # Shared assertions, timers, fail-closed stat, and repo sandboxes
│   ├── tier1_static.sh         # Tier 1: Static & syntax validation (<10.0s)
│   ├── tier2_unit.sh           # Tier 2: Unit & component isolation (<1.0s)
│   ├── tier3_integration.sh    # Tier 3: Integration & sandbox E2E (<3.0s)
│   ├── tier4_perf.sh           # Tier 4: Performance & benchmarking (<8.0s)
│   ├── tier5_adversarial.sh    # Tier 5: Adversarial edge cases & stress tests (<15.0s)
│   └── security_harness.sh     # Security regression & CI governance suite (<15.0s)
├── tmux/                       # Tmux TrueColor configuration
│   └── tmux.conf.symlink       # Terminal multiplexer settings (~/.tmux.conf)
├── vi/                         # Vim fallbacks
│   └── vimrc.symlink           # Clean Vim fallback configuration (~/.vimrc)
├── PROJECT.md                  # System architecture & interface contracts
├── TEST_INFRA.md               # Test framework specification & SLAs
└── bootstrap.sh                # Idempotent installation script
```

______________________________________________________________________

## Installation & Testing

### Installation

To bootstrap the configurations into your home directory:

```bash
./bootstrap.sh
```

`bootstrap.sh` performs the following steps:

1. Hardens `~/.ssh` and symlinks `ssh/config`.
1. Runs OS-specific initialization from `os/$(uname -s)/install.sh`.
1. Symlinks `bin/` to `~/.bin` and links all `*.symlink` files and directories to `~/.<name>`.
1. Executes topical `install.sh` scripts across all modules.

### Running Tests

Validate syntax, unit behavior, isolated sandbox integration, startup performance, adversarial stress cases, and security guardrails:

```bash
# Run all 5 test tiers and auto-discovered security suites
./test/test_dotfiles.sh --all

# Strict CI mode (fails if any test is skipped)
CI=true ./test/test_dotfiles.sh --all

# Run specific test tiers
./test/test_dotfiles.sh --tier-1    # Static & syntax validation
./test/test_dotfiles.sh --tier-2    # Unit tests & component isolation
./test/test_dotfiles.sh --tier-3    # Integration & sandbox E2E
./test/test_dotfiles.sh --tier-4    # Performance & benchmarking
./test/test_dotfiles.sh --tier-5    # Adversarial stress & edge cases
./test/test_dotfiles.sh --security  # Security regression suites (test/security_*.sh)

# List available tiers and SLA targets
./test/test_dotfiles.sh --list
```
