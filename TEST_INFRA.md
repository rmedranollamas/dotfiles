# Dotfiles Test Infrastructure Specification

This document details the architecture, design principles, test tiers, security regression suites, sandbox isolation mechanics, and execution instructions for the automated dotfiles testing harness.

______________________________________________________________________

## 1. Architectural Overview & Design Principles

The testing framework employs a 5-tier pyramid paired with auto-discovered security regression suites (`test/security_*.sh`), designed for deterministic isolated sandbox execution, fail-closed CI enforcement, and performance regression prevention across Linux (`ubuntu-24.04`) and macOS (`macos-15`).

```text
                    +----------------------------------+
                    | Security Suites (security_*.sh)  |  < 65.0s total (10-30s/script)
                    +----------------------------------+
                 +----------------------------------------+
                 |     Tier 5: Adversarial Stress         |  < 15.0s SLA
                 +----------------------------------------+
              +----------------------------------------------+
              |        Tier 4: Performance & Benchmarks      |  < 8.0s SLA
              +----------------------------------------------+
           +----------------------------------------------------+
           |           Tier 3: Integration & Sandbox E2E        |  < 15.0s SLA
           +----------------------------------------------------+
        +----------------------------------------------------------+
        |           Tier 2: Unit & Component Isolation             |  < 8.0s SLA
        +----------------------------------------------------------+
     +----------------------------------------------------------------+
     |             Tier 1: Static & Syntax Validation                 |  < 25.0s SLA
     +----------------------------------------------------------------+
```

### Core Design Principles

1. **True Sandbox Isolation**: Integration, benchmark, adversarial, and security suites use `create_test_sandbox` / `create_sandbox_repo` / `make_sandbox_home` to isolate `HOME`, `XDG_*` (`XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, `XDG_STATE_HOME`, `XDG_DATA_HOME`), and repo copies under `${SANDBOX_HOME}/repo` with stubbed `sudo`/`defaults` binaries, guaranteeing zero mutations to the live repository (`$PROJECT_ROOT`) or host system.
1. **Fail-Closed Verification**: Commands capture real exit codes under `set -eo pipefail` (no `$(... || true); $?` masking), permission checks use `get_file_mode` / `assert_file_mode` (failing if `stat` cannot inspect a file), unknown CLI flags exit `1`, and `CI=true` / `STRICT_TESTS=1` fails any suite with skipped tests.
1. **Real Production Code Under Test**: Unit and adversarial tests dynamically extract production functions (`load_profile_path_helpers` from `bash/profile.symlink`) and execute real scripts (`bin/git-clean.sh`, `bin/epylint.sh`, `bash/bashrc.d.symlink/*.sh`, `bootstrap.sh`, `os/*/install.sh`) rather than inline copies. `test/security_harness.sh` enforces zero inline reimplementations of production helpers in `test/*.sh`.
1. **Realistic Latency Budgets**: Each tier and security suite enforces explicit millisecond budgets tuned for cross-platform CI runners (`ubuntu-24.04` and `macos-15`).

______________________________________________________________________

## 2. Test Tier & Security Suite Specifications

### Shared Test Helpers (`test/test_helpers.sh`)

- **Assertions**: `assert_eq`, `assert_ne`, `assert_contains`, `assert_not_contains <needle> <haystack> [msg]`, `assert_match`, `assert_exit_code`, `assert_nonzero`, `assert_file_exists`, `assert_not_exists`, `assert_dir_exists`, `assert_symlink`, `assert_file_mode [-L] <path> <expected_octal> [msg]`.
- **Utilities**: `get_file_mode [-L] <path>`, `load_profile_path_helpers [profile_path]`, `make_sandbox_home <base_dir>`, `create_test_sandbox`, `create_sandbox_repo`, `cleanup_test_sandbox`, `enforce_no_skips_in_ci`, `tier_summary` (writes structured counts to `DOTFILES_TEST_STATS_FILE`).

### Tier 1: Static & Syntax Validation (`test/tier1_static.sh`)

- **SLA Budget**: \<25.0 s
- **Scope**:
  - **Shell Syntax**: `bash -n` validation across all tracked shell scripts (`*.sh`, `git-prompt.bash`, `bash/*.symlink`).
  - **ShellCheck**: `shellcheck -S error` on all `*.sh` scripts (excluding vendored `git-prompt.bash`) and `shellcheck -S error -s bash` on `bash/*.symlink` shell files.
  - **Emacs Lisp Validation**: Batch S-expression syntax parsing (`emacs -Q --batch`) across all tracked `.el` files and `emacs.symlink`, failing if `parsed_count == 0` or Emacs exits non-zero.
  - **SSH Client Routing & Directives**: Domain hygiene & `Include ~/.ssh/config.local` checks, plus `ssh -F ssh/config -G <host>` across `localhost`, `example.com`, `github.com`, and `gist.github.com`, asserting `forwardagent no`, `forwardx11 no`, `identitiesonly yes`, `passwordauthentication no`, `stricthostkeychecking ask|yes`, `hashknownhosts yes`, and host-specific `ControlMaster`/`ControlPersist` settings, plus fail-closed `0600|0640|0644` repository mode checks.
  - **Language & Config Checks**: `python3 -m py_compile` (with isolated `PYTHONPYCACHEPREFIX`) on `python/pythonrc.symlink` and extracted Python statements in `python/pdbrc.symlink`, `git config --file git/gitconfig.symlink --list`, `perl -c misc/latexmkrc.symlink`, and YAML syntax validation (`PyYAML` or Ruby `YAML`) for `.github/workflows/ci.yml`, `.github/dependabot.yml`, and `.pre-commit-config.yaml`.
  - **Symlink Source Declarations & Permissions**: Verification of all 16 canonical `*.symlink` sources, `tmux/` migration, `+x` executable bits across scripts (including `tier5_adversarial.sh` and `security_*.sh`), fail-closed `printf` format-string safety linting, and `.gitignore` coverage for `custom.el` and `secrets.sh`.

### Tier 2: Unit & Component Isolation (`test/tier2_unit.sh`)

- **SLA Budget**: \<8.0 s
- **Scope**:
  - **Path Manipulation & Profile Behavior (`bash/profile.symlink`)**: Dynamically loads real `path_contains`, `path_prepend`, `path_append`, and `dedup_path` via `load_profile_path_helpers`, plus E2E `profile.symlink` tests (locale fallback, `~/.cargo/env`, `secrets.sh` mode `400`, `local.sh` permission rejections, helper `unset -f` cleanup).
  - **Bash Modules (`bash/bashrc.symlink`, `bash/bashrc.d.symlink/*.sh`)**: Behavioral tests for `aliases.sh` (`eza`/`lsd`/`bat`/`batcat`/plain `ls`/Darwin), `less.sh` (`man()` `LESS_TERMCAP_*` isolation, missing `lesspipe`), `bash.sh` (`TERM`, `shopt`, PTY `stty stop undef`), `colors.sh` (cache creation, counter-verified cache hit, mtime invalidation, symlink refusal), `history.sh` (`shopt`, trusted/symlinked `fzf`), `python.sh` (`pip-update`, `_pipenv_completion`), and `bashrc.symlink` (`source_all` `nullglob` restoration, `.bash` sourcing, lazy `_load_nvm`).
  - **Git Maintenance (`bin/git-clean.sh`)**: Real temporary local + bare-remote git repos testing protected branches, interactive `[y/N]` prompts, `--gc-only`/`-g` (`cleanup_gc()`), `--dry-run`/`-n`, short/combined flags, and `get_default_branch()` precedence.
  - **Python Linter Cascade (`bin/epylint.sh`)**: Executable shims in isolated `PATH` testing `ruff` -> `epylint` -> `pylint` -> warning fallback, `sed` `[W]`/`[C]` rewriting, exit-0 suppression, and special characters.
  - **Bootstrap Symlink Helper (`link_file`)**: Initial creation, idempotent re-run, `.bak` conflict backup, and broken symlink replacement.

### Tier 3: Integration & Sandbox E2E (`test/tier3_integration.sh`)

- **SLA Budget**: \<15.0 s
- **Scope**:
  - **Bootstrap Full Lifecycle (`bootstrap.sh`)**: Pristine sandbox install, 17-symlink target mapping, idempotency, re-pointing symlinks to different targets, `.bak` timestamp collision loop, `setup_directories` skipping symlinked directories, and `DOTFILES_SKIP_OS_SETUP=0` dispatch with `sudo -k`.
  - **OS Installers (`os/Linux/install.sh`, `os/Darwin/install.sh`)**: Sandboxed execution with shimmed `apt-get`/`dpkg`/`sudo`/`defaults`/`killall`, verifying package install flows, `sudo -k`, PTY vs non-TTY `killall` guards, and symlinked `os.install.log` `exit 1` refusal.
  - **Login & Interactive Shell Chain (`bash -l` / `bash -i`)**: Full `~/.bash_profile` -> `~/.profile` -> `~/.bashrc` -> `~/.bashrc.d/*.sh` initialization, PTY SSH+TTY auto-tmux attachment (and suppression inside `TMUX` or non-TTY), positive `~/.local/bin`, `~/.cargo/env`, `$PNPM_HOME/bin`, and lazy `_load_nvm` E2E.
  - **Platform Modules (`platform/Linux.sh`, `platform/Darwin.sh`)**: Snap/Flatpak PATHs, counter-verified `brew shellenv` cache hits & mtime invalidation, symlinked cache refusal, `command_not_found_handle`, Darwin `OPENBLAS`/`Emacs.app`, and `Emacs.clr` cleanup.
  - **Emacs, Tmux, SSH & Live-Repo Isolation**: Batch Emacs startup, isolated `tmux -S` syntax check, strict `0700`/`0600`/`0644` SSH permissions, and zero mutation of `$PROJECT_ROOT`.

### Tier 4: Performance & Benchmarking (`test/tier4_perf.sh`)

- **SLA Budget**: \<8.0 s
- **Scope**:
  - **Interactive & Login Bash Startup Latency**: Multi-iteration `bash -i -c "exit 0"` and `bash -l -c true` benchmarks against `<150ms` CI budgets.
  - **Warm vs Cold Cache Startup**: Verifies warm `colors.sh` / `brew` cache startup avoids spawning `dircolors`/`brew`.
  - **Interactive Sourcing & Prompt Structure**: Verifies `PS1`, `_run_precmd_functions`, and zero top-level command substitutions in `prompt.sh`.
  - **Batch Emacs Startup Latency**: Enforces `<800ms` Linux / `<1500ms` macOS batch Emacs budgets.

### Tier 5: Adversarial Stress & Edge Cases (`test/tier5_adversarial.sh`)

- **SLA Budget**: \<15.0 s
- **Scope**:
  - **Prompt Stress (500x renders)**: 500 renders outside and inside Git, asserting zero errors, zero background jobs, intact `PS1`, and latency bounds.
  - **Lazy Completion Stress**: `complete -D`, `124` retry handoff, self-unsetting, `g` alias binding, and 100 dynamic completion evaluations.
  - **`git-clean.sh` Adversarial Safety**: Special-character & leading-dash branches, spaces, detached `HEAD`, dirty working trees, non-git dirs, and invalid `--base`.
  - **Path Helper Stress**: 500x prepend/append idempotency, colon floods, and glob metacharacters (`set -f`) using real functions loaded from `bash/profile.symlink`.

### Security Regression Suites (`test/security_*.sh`)

- **SLA Budget**: \<65.0 s total (per-script: 10.0–30.0 s)
- **Auto-Discovery**: `./test/test_dotfiles.sh` automatically discovers and runs all `test/security_*.sh` scripts in sorted order and displays per-script assertion counts (`Xp/Yf/Zs`) and durations in the summary table.
- **`test/security_emacs.sh` (10.0s SLA)**: Empirical batch Emacs tests covering all 10 Emacs files (`early-init.el`, `emacs.symlink`, `0package-config.el`, `load.d/*-config.el`) for state redirection, load order, fail-closed missing `security-config`, signed packages/TLS, RCE/dir-locals blocking, backup/auto-save exclusions, `server-socket-dir`, EasyPG, and functional UI/Python/LaTeX/behaviour/Darwin settings.
- **`test/security_harness.sh` (30.0s SLA)**: Fail-closed CLI runner behavior (with isolated `CI`/`STRICT_TESTS` unsetting + explicit `CI=true` skip enforcement verification), zero exit-code masking/`$BASHPID` tautologies, unconditional anti-duplication guard banning inline helper copies in `test/*.sh`, sandbox isolation invariants, CI workflow SHA pinning & permissions, and zero tracked private keys or corporate domains (`SEC-011`).
- **`test/security_shell.sh` (10.0s SLA)**: Prompt command-injection defense, interactive PTY `pythonrc.symlink` history persistence & symlink refusal, `sys.path` CWD-symlink sanitization, PTY `pdbrc.symlink` `fixecho` `termios.ECHO` restoration, `epylint.sh` option-injection defense, cache symlink/mode defenses, `completion.sh` POSIX & trust checks, `bootstrap.sh` & `os/Darwin/install.sh` safety guards, `inputrc` `bind -f`, and PTY `HISTIGNORE` suppression.
- **`test/security_tools.sh` (15.0s SLA)**: PTY `ssh/install.sh` keygen & permission hardening, `ssh/config` routing/ControlPath hashing/hardening, sandbox `git/gitconfig.symlink` signing/fsck/protocol/include behavior, global & local `.gitignore` secret/lockfile rules, live `vim` security & no-swapfile/backup behavior, all 4 `tmux.conf.symlink` clipboard branches, and `misc/latexmkrc.symlink` Perl evaluation.

______________________________________________________________________

## 3. Test Runner CLI Usage

```bash
# Run complete test suite (Tiers 1-5 + all security_*.sh suites)
./test/test_dotfiles.sh
./test/test_dotfiles.sh --all

# Strict CI mode (fails on any skipped test)
CI=true ./test/test_dotfiles.sh --all

# Run specific tiers or security suites
./test/test_dotfiles.sh --tier-1    # Static & syntax validation
./test/test_dotfiles.sh --tier-2    # Unit tests & component isolation
./test/test_dotfiles.sh --tier-3    # Integration & sandbox E2E
./test/test_dotfiles.sh --tier-4    # Performance & benchmarking
./test/test_dotfiles.sh --tier-5    # Adversarial stress & edge cases
./test/test_dotfiles.sh --security  # Auto-discovered security_*.sh suites

# Combine verbose mode with selective or full runs
./test/test_dotfiles.sh -v --tier-1

# List available tiers and SLA targets
./test/test_dotfiles.sh --list
```

______________________________________________________________________

## 4. Test File Structure

```text
test/
├── test_dotfiles.sh       # Unified master test runner CLI with per-suite & aggregate reporting
├── test_helpers.sh        # Shared assertions, timers, fail-closed stat, profile loader, sandbox utilities
├── tier1_static.sh        # Tier 1: Static & syntax validation (<25.0s)
├── tier2_unit.sh          # Tier 2: Unit & component isolation (<8.0s)
├── tier3_integration.sh   # Tier 3: Integration & sandbox E2E (<15.0s)
├── tier4_perf.sh          # Tier 4: Performance & benchmarking (<8.0s)
├── tier5_adversarial.sh   # Tier 5: Adversarial stress & edge cases (<15.0s)
├── security_emacs.sh      # Security regression: Emacs hardening & functional behavior (<10.0s)
├── security_harness.sh    # Security regression: Harness, CI governance & anti-duplication (<30.0s)
├── security_shell.sh      # Security regression: Shell, Python REPL/pdb & Bootstrap (<10.0s)
└── security_tools.sh      # Security regression: SSH, Git, Vim, Tmux & LaTeXmk (<15.0s)
```
