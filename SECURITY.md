# Security Policy

## Supported Versions

Security fixes and hardening updates are maintained on the `main` branch of `rmedranollamas/dotfiles`.

| Branch | Supported |
| ------ | --------- |
| `main` | Yes       |

## Reporting a Vulnerability

Please **do not** report security vulnerabilities, leaked credentials, or sensitive host details in public GitHub issues or pull requests.

Instead, report vulnerabilities privately using one of the following channels:

1. **GitHub Private Vulnerability Reporting**: Open a confidential security advisory via the repository's **Security -> Advisories -> Report a vulnerability** page on GitHub.
2. **Direct Maintainer Contact**: Contact `@rmedranollamas` directly if private advisories are unavailable.

Please include:

- A clear description of the issue and affected file(s).
- Steps to reproduce or a minimal proof of concept.
- Potential impact (e.g., command injection, privilege escalation, secret exposure, supply-chain risk).

You can expect an initial acknowledgement within **72 hours** and status updates as remediation progresses.

## Security Scope

The following components are in scope for security reports and hardening reviews:

- **Bootstrap & OS Installers**: `bootstrap.sh`, `os/Linux/install.sh`, `os/Darwin/install.sh`
- **Shell Environment & Utilities**: `bash/`, `bin/git-clean.sh`, `bin/epylint.sh`
- **SSH Configuration & Key Management**: `ssh/config`, `ssh/install.sh`
- **Editor & Tool Configurations**: `emacs/`, `git/`, `python/`, `tmux/`, `misc/`, `vi/`
- **CI/CD & Test Harness**: `.github/workflows/`, `.github/dependabot.yml`, `test/`

## Security Controls & Expectations

- **No Committed Secrets or Internal Endpoints**: Private keys, tokens, `~/.config/shell/secrets.sh`, `custom.el`, and internal corporate hostnames must never be committed. CI scans all tracked files on every pull request and push.
- **Least-Privilege Automation**: GitHub Actions workflows enforce `permissions: {}` at top level, explicit per-job read-only permissions, `persist-credentials: false`, explicit `timeout-minutes`, and full 40-character commit SHA pinning for third-party actions.
- **Strict File Permissions**: Sensitive user directories and SSH configurations enforce `0700` / `0600` permissions, verified fail-closed in automated tests.
- **Isolated Testing**: Integration, benchmark, and adversarial test suites execute against isolated repository copies inside temporary sandbox directories without mutating the live repository or host environment.
