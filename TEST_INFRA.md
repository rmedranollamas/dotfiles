# Dotfiles Test Infrastructure Specification

This document details the architecture, design principles, test tiers, security regression suites, sandbox isolation mechanics, and execution instructions for the automated dotfiles testing harness.

______________________________________________________________________

## 1. Architectural Overview & Design Principles

The testing framework employs a 5-tier pyramid paired with auto-discovered security regression suites (`test/security_*.sh`), designed for deterministic isolated sandbox execution, fail-closed CI enforcement, and performance regression prevention across Linux (`ubuntu-24.04`) and macOS (`macos-15`).

```text
                    +----------------------------------+
                    | Security Suites (security_*.sh)  |  < 15.0s SLA
                    +----------------------------------+
                 +----------------------------------------+
                 |     Tier 5: Adversarial Stress         |  < 15.0s SLA
                 +----------------------------------------+
              +----------------------------------------------+
              |        Tier 4: Performance & Benchmarks      |  < 8.0s SLA
              +----------------------------------------------+
           +----------------------------------------------------+
           |           Tier 3: Integration & Sandbox E2E        |  < 3.0s SLA
           +----------------------------------------------------+
        +----------------------------------------------------------+
        |           Tier 2: Unit & Component Isolation             |  < 1.0s SLA
        +----------------------------------------------------------+
     +----------------------------------------------------------------+
     |             Tier 1: Static & Syntax Validation                 |  < 10.0s SLA
     +----------------------------------------------------------------+
```

### Core Design Principles

1. **True Sandbox Isolation**: Integration, benchmark, and adversarial suites copy the repository into `${SANDBOX_HOME}/repo` (excluding `.git`, `logs`, `elpa`, and `auto-saves`) with stubbed `sudo`/`defaults` binaries, guaranteeing zero mutations to the live repository (`$PROJECT_ROOT`) or host system.
1. **Fail-Closed Verification**: Commands capture real exit codes under `set -eo pipefail` (no `$(... || true); $?` masking), permission checks fail if `stat` cannot inspect a file, unknown CLI flags exit `1`, and `CI=true` / `STRICT_TESTS=1` fails any tier with skipped tests.
1. **Isolated Component Testing**: Unit tests use trapped temporary directories (`TIER2_TMP`) and controlled minimal `PATH` directories so host-installed binaries in `/usr/bin` cannot mask fallback cascades.
1. **Realistic Latency Budgets**: Each tier and benchmark enforces explicit millisecond budgets tuned for cross-platform CI runners (`ubuntu-24.04` and `macos-15`).

______________________________________________________________________

## 2. Test Tier & Security Suite Specifications

### Tier 1: Static & Syntax Validation (`test/tier1_static.sh`)

- **SLA Budget**: \<10.0 s
- **Scope**:
  - **Shell Syntax**: `bash -n` validation across all tracked shell scripts (`*.sh`, `git-prompt.bash`, `bash/*.symlink`).
  - **ShellCheck**: `shellcheck -S error` on all `*.sh` scripts (excluding vendored `git-prompt.bash`) and `shellcheck -S error -s bash` on `bash/*.symlink` shell files.
  - **Emacs Lisp Validation**: Batch S-expression syntax parsing (`emacs -Q --batch`) across all tracked `.el` files and `emacs.symlink`, failing if `parsed_count == 0` or Emacs exits non-zero.
  - **SSH Client Routing & Directives**: `ssh -F ssh/config -G <host>` across `localhost`, `github.com`, `server.m3drano.ch`, and `test-node.gce.compute.m3drano.ch`, asserting `forwardagent no`, `forwardx11 no`, `identitiesonly yes`, `passwordauthentication no`, `stricthostkeychecking ask|yes`, and `hashknownhosts yes`, plus fail-closed `0600|0640|0644` repository mode checks.
  - **Language & Config Checks**: `python3 -m py_compile` (with isolated `PYTHONPYCACHEPREFIX`) on `python/pythonrc.symlink`, `git config --file git/gitconfig.symlink --list`, and `perl -c misc/latexmkrc.symlink`.
  - **Symlink Source Declarations & Permissions**: Verification of all 16 canonical `*.symlink` sources, `tmux/` migration, `+x` executable bits across scripts (including `tier5_adversarial.sh` and `security_*.sh`), fail-closed `printf` format-string safety linting, and `.gitignore` coverage for `custom.el` and `secrets.sh`.

### Tier 2: Unit & Component Isolation (`test/tier2_unit.sh`)

- **SLA Budget**: \<1.0 s
- **Scope**:
  - **Temp Directory Consolidation**: All unit test fixtures live under a single trapped `$TIER2_TMP`.
  - **Path Manipulation Helpers (`profile.symlink`)**: `path_contains`, `path_prepend`, `path_append`, and `dedup_path`.
  - **Alias Cascades (`bash/bashrc.d.symlink/aliases.sh`)**: Deterministic `eza` / `lsd` / `bat` / core alias assertions using isolated `PATH` directories.
  - **Git Maintenance (`bin/git-clean.sh`)**: Protected branch logic (`main`, `master`, `develop`, `dev`, `staging`, `release`, `production`, `trunk`, `CURRENT_BRANCH`) and CLI flag handling.
  - **Python Linter Cascade (`bin/epylint.sh`)**: Priority cascade (`ruff` -> `epylint` -> `pylint` -> warning fallback) using a controlled minimal `EMPTY_BIN` directory containing only `basename` and `sed` symlinks.
  - **Bootstrap Symlink Helper (`link_file`)**: Initial creation, idempotent re-run, `.bak` conflict backup, and broken symlink replacement.

### Tier 3: Integration & Sandbox E2E (`test/tier3_integration.sh`)

- **SLA Budget**: \<3.0 s
- **Scope**:
  - **Isolated Repo Sandbox Bootstrap**: Executes `${SANDBOX_REPO}/bootstrap.sh` with `HOME=$SANDBOX_HOME`, `DOTFILES_SKIP_OS_SETUP=1`, `DOTFILES_LOG_DIR=$SANDBOX_HOME/logs`, and `PATH="$SANDBOX_HOME/mock_bin:$PATH"`.
  - **Dotfile Target Mapping**: Verifies all 17 symlinked dotfiles and `~/.bin` resolve into `$SANDBOX_REPO` (not live `$PROJECT_ROOT`).
  - **Bootstrap Idempotency**: Re-executing bootstrap exits `0`, generates zero new `.bak` files, and preserves all symlinks.
  - **Interactive Bash Initialization**: `env -u SSH_CONNECTION -u TMUX HOME=$SANDBOX_HOME bash -i` exits `0` and loads aliases and `PS1`.
  - **Batch Emacs Initialization**: `HOME=$SANDBOX_HOME emacs -Q --batch -l early-init.el -l ~/.emacs --eval "(kill-emacs 0)"` exits `0`.
  - **Tmux Configuration**: `tmux -f ~/.tmux.conf -S "$SANDBOX_HOME/tmux.sock" start-server \; kill-server` exits `0` without writing to `/tmp/tmux-$UID/`.
  - **SSH Security & Permissions**: Fail-closed `stat` enforcement of `0700` on `~/.ssh`, strict `0600` on `~/.ssh/config` and private keys, and `0644` on public keys.
  - **Zero Live-Repo Mutation**: Verifies `$PROJECT_ROOT/logs` is not created and `git status --porcelain` is unchanged.

### Tier 4: Performance & Benchmarking (`test/tier4_perf.sh`)

- **SLA Budget**: \<8.0 s
- **Scope**:
  - **Interactive Bash Startup Latency**: 10-iteration `env -u SSH_CONNECTION -u TMUX bash -i -c "exit 0"` benchmark enforced against `<150ms` CI budget (`<40ms` local target).
  - **Interactive Sourcing & Prompt Structure**: Verifies interactive Bash initializes `PS1` and `_run_precmd_functions`, and asserts `prompt.sh` defines its functions with zero top-level command substitutions.
  - **Batch Emacs Startup Latency**: Captures real exit code (fails on non-zero) and enforces `<800ms` Linux / `<1500ms` macOS latency budgets with no bypasses.
  - **Harness Overhead**: Confirms total Tier 4 runtime stays within budget.

### Tier 5: Adversarial Stress & Edge Cases (`test/tier5_adversarial.sh`)

- **SLA Budget**: \<15.0 s
- **Scope**:
  - **Prompt Stress (500x renders)**: Executes 500 prompt renders both outside and inside a synthetic Git repository (using `-c commit.gpgsign=false`), asserting zero render errors, zero leaked background jobs, intact `PS1`, accurate `(Git:main)` expansion, clean reset outside Git, and latency bounds.
  - **Lazy Completion Stress**: Verifies `complete -D` registration, `124` readline retry handoff, self-unsetting, `g` alias binding, graceful fallback, and 100 consecutive dynamic completion loader evaluations with zero errors.
  - **`git-clean.sh` Adversarial Safety**: Fuzzes special-character branches, leading-dash branch names, unmerged branches, protected branches, and detached `HEAD` state.
  - **Path Helper Stress**: 500x redundant prepend/append idempotency, colon floods, and real glob metacharacters (`dir*glob`, `a?b`) in a directory with matching entries to verify `set -f` protection.

### Security Regression Suites (`test/security_*.sh`)

- **SLA Budget**: \<15.0 s
- **Auto-Discovery**: `./test/test_dotfiles.sh` automatically discovers and runs all `test/security_*.sh` scripts in sorted order during default, `--all`, and `--security` runs.
- **`test/security_harness.sh`**: Verifies fail-closed CLI behavior (`--unknown-flag` exits `1`, `-v --tier-1` executes Tier 1), absence of exit-code masking and `$BASHPID` tautologies, sandbox isolation invariants, CI workflow least-privilege permissions and 40-char SHA pinning, Dependabot/governance files, and zero tracked private-key headers or corporate internal domains.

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
├── test_dotfiles.sh       # Unified master test runner CLI
├── test_helpers.sh        # Shared assertions, timers, fail-closed stat, sandbox repo utilities
├── tier1_static.sh        # Tier 1: Static & syntax validation (<10.0s)
├── tier2_unit.sh          # Tier 2: Unit & component isolation (<1.0s)
├── tier3_integration.sh   # Tier 3: Integration & sandbox E2E (<3.0s)
├── tier4_perf.sh          # Tier 4: Performance & benchmarking (<8.0s)
├── tier5_adversarial.sh   # Tier 5: Adversarial stress & edge cases (<15.0s)
└── security_harness.sh    # Security regression & CI governance suite (<15.0s)
```
