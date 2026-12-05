#!/usr/bin/env bash
# -*- mode: sh -*-
# ==============================================================================
# security_emacs.sh - Empirical Emacs security regression tests
# Covers: SEC-002, SEC-003, SEC-004, SEC-005, SEC-019, SEC-020, SEC-021,
#         SEC-022, SEC-043, SEC-044, SEC-045, SEC-046
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=test/test_helpers.sh
source "${SCRIPT_DIR}/test_helpers.sh"

TIER_NAME="Security Regression - Emacs Hardening"
SLA_MS=10000
TIER_START=$(get_time_ns)

tier_header "${TIER_NAME}" "<${SLA_MS}ms"

if ! command -v emacs >/dev/null 2>&1; then
  fail "Emacs binary check" "emacs binary not found in PATH"
  exit 1
fi

# Create an isolated sandbox HOME outside /tmp so normal-backup-enable-predicate
# and ^/(private/)?tmp/ exclusions do not mask tests for ~/.env, ~/.ssh, or notes.txt.
if [[ -d /var/tmp && -w /var/tmp ]]; then
  SANDBOX_HOME="$(mktemp -d /var/tmp/dotfiles_emacs_sec_XXXXXX)"
else
  SANDBOX_HOME="$(mktemp -d)"
fi
trap 'if [[ -n "${SANDBOX_HOME:-}" && -d "${SANDBOX_HOME}" ]]; then rm -rf "${SANDBOX_HOME}"; fi' EXIT

STATE_HOME="${SANDBOX_HOME}/state"
ln -s "${PROJECT_ROOT}/emacs/emacs.symlink" "${SANDBOX_HOME}/.emacs"
ln -s "${PROJECT_ROOT}/emacs/emacs.d.symlink" "${SANDBOX_HOME}/.emacs.d"

# Portable fail-closed octal file mode helper (Linux stat -c / macOS stat -f)
get_mode() {
  local target="$1"
  stat -c "%a" "$target" 2>/dev/null || stat -f "%Lp" "$target" 2>/dev/null || return 1
}

# Execute Elisp code from a file inside isolated batch Emacs with early-init + .emacs.
# (Avoids heredocs inside $(...) which fail under macOS Bash 3.2 parser.)
EVAL_SCRIPT="${SANDBOX_HOME}/eval_probe.el"
run_emacs_batch_file() {
  local script_file="$1"
  local rc=0
  env -u XDG_RUNTIME_DIR \
    HOME="${SANDBOX_HOME}" \
    XDG_STATE_HOME="${STATE_HOME}" \
    SANDBOX_HOME="${SANDBOX_HOME}" \
    emacs -Q --batch \
      -l "${SANDBOX_HOME}/.emacs.d/early-init.el" \
      -l "${SANDBOX_HOME}/.emacs" \
      -l "${script_file}" || rc=$?
  rm -f "${script_file}"
  return "${rc}"
}

# ------------------------------------------------------------------------------
# 1. SEC-020: Clean batch startup & zero writes inside emacs/emacs.d.symlink/
# ------------------------------------------------------------------------------
info "1. SEC-020: Clean startup, zero repo writes, and private 0700 state redirection"

REPO_EMACS_D="${PROJECT_ROOT}/emacs/emacs.d.symlink"
BEFORE_TREE="$(find "${REPO_EMACS_D}" -mindepth 1 | sort)"

cat <<'EOF' > "${EVAL_SCRIPT}"
(run-hooks 'after-init-hook)
(run-hooks 'emacs-startup-hook)
(let* ((state (file-name-as-directory (expand-file-name dotfiles-emacs-state-dir)))
       (paths (list
               (cons "custom-file" custom-file)
               (cons "package-user-dir" package-user-dir)
               (cons "package-gnupghome-dir" package-gnupghome-dir)
               (cons "auto-save-list-file-prefix" auto-save-list-file-prefix)
               (cons "nsm-settings-file" nsm-settings-file)
               (cons "tramp-persistency-file-name" tramp-persistency-file-name)
               (cons "url-configuration-directory" url-configuration-directory)
               (cons "ido-save-directory-list-file" ido-save-directory-list-file)
               (cons "bookmark-default-file" bookmark-default-file)
               (cons "recentf-save-file" recentf-save-file)
               (cons "save-place-file" save-place-file)
               (cons "eshell-directory-name" eshell-directory-name)
               (cons "transient-history-file" transient-history-file)
               (cons "transient-levels-file" transient-levels-file)
               (cons "transient-values-file" transient-values-file)
               (cons "projectile-cache-file" projectile-cache-file)
               (cons "projectile-known-projects-file" projectile-known-projects-file)))
       (bad nil))
  (dolist (pair paths)
    (unless (and (stringp (cdr pair))
                 (string-prefix-p state (expand-file-name (cdr pair))))
      (push (format "%s=%S" (car pair) (cdr pair)) bad)))
  (let ((as-target (cadr (car auto-save-file-name-transforms))))
    (unless (and (stringp as-target)
                 (string-prefix-p state (expand-file-name as-target)))
      (push (format "auto-save-file-name-transforms=%S" auto-save-file-name-transforms) bad)))
  (if bad
      (progn
        (princ (format "BAD_STATE_PATHS=%S\n" bad))
        (kill-emacs 1))
    (princ "STATE_PATHS_OK=t\n")))
EOF
if STARTUP_OUT=$(run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  STARTUP_RC=0
else
  STARTUP_RC=$?
fi

AFTER_TREE="$(find "${REPO_EMACS_D}" -mindepth 1 | sort)"

assert_exit_code 0 "${STARTUP_RC}" "Batch Emacs startup (early-init.el + .emacs + startup hooks) exits 0"
assert_contains "STATE_PATHS_OK=t" "${STARTUP_OUT}" "All mutable Emacs state variables point inside dotfiles-emacs-state-dir"
assert_eq "${BEFORE_TREE}" "${AFTER_TREE}" "Zero files or directories created inside emacs/emacs.d.symlink/"

for priv_dir in \
  "${STATE_HOME}/emacs" \
  "${STATE_HOME}/emacs/auto-saves" \
  "${STATE_HOME}/emacs/auto-save-list" \
  "${SANDBOX_HOME}/.saves"; do
  assert_dir_exists "${priv_dir}" "Private state directory exists: ${priv_dir#"${SANDBOX_HOME}/"}"
  dir_mode="$(get_mode "${priv_dir}" || echo "ERR")"
  assert_eq "700" "${dir_mode}" "Private state directory has 0700 mode: ${priv_dir#"${SANDBOX_HOME}/"}"
done

# ------------------------------------------------------------------------------
# 2. SEC-022: Load order, single load of security-config, fail-closed if missing
# ------------------------------------------------------------------------------
info "2. SEC-022: Load order (security-config first & once, custom.el last, fail closed)"

SENTINEL_CUSTOM="${STATE_HOME}/emacs/custom.el"
cat <<'EOF' > "${SENTINEL_CUSTOM}"
(defvar dotfiles-test-custom-saw-security (bound-and-true-p package-check-signature))
(defvar dotfiles-test-custom-after-ui (featurep 'ui-config))
EOF

cat <<'EOF' > "${EVAL_SCRIPT}"
(let* ((files (delq nil (mapcar #'car (reverse load-history))))
       (sec-indices nil)
       (pkg-idx nil)
       (ui-idx nil)
       (custom-idx nil)
       (idx 0))
  (dolist (f files)
    (cond
     ((string-match-p "/security-config\\(\\.elc?\\)?\\'" f)
      (push idx sec-indices))
     ((and (null pkg-idx) (string-match-p "/0package-config\\(\\.elc?\\)?\\'" f))
      (setq pkg-idx idx))
     ((and (null ui-idx) (string-match-p "/ui-config\\(\\.elc?\\)?\\'" f))
      (setq ui-idx idx))
     ((and (null custom-idx) (string-match-p "/custom\\.el\\'" f))
      (setq custom-idx idx)))
    (setq idx (1+ idx)))
  (princ (format "SEC_COUNT=%d\n" (length sec-indices)))
  (princ (format "SEC_BEFORE_PKG=%S\n"
                 (and (= (length sec-indices) 1) pkg-idx (< (car sec-indices) pkg-idx))))
  (princ (format "CUSTOM_LAST=%S\n"
                 (and pkg-idx ui-idx custom-idx (< pkg-idx ui-idx) (< ui-idx custom-idx))))
  (princ (format "CUSTOM_SAW_SEC=%S\n" (bound-and-true-p dotfiles-test-custom-saw-security)))
  (princ (format "CUSTOM_AFTER_UI=%S\n" (bound-and-true-p dotfiles-test-custom-after-ui))))
EOF
if ORDER_OUT=$(run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  ORDER_RC=0
else
  ORDER_RC=$?
fi
rm -f "${SENTINEL_CUSTOM}"

assert_exit_code 0 "${ORDER_RC}" "Load-order inspection exited cleanly"
assert_contains "SEC_COUNT=1" "${ORDER_OUT}" "security-config.el loaded exactly once (no double load)"
assert_contains "SEC_BEFORE_PKG=t" "${ORDER_OUT}" "security-config.el loaded strictly before 0package-config.el"
assert_contains "CUSTOM_LAST=t" "${ORDER_OUT}" "custom.el loaded strictly after 0package-config.el and load.d modules"
assert_contains "CUSTOM_SAW_SEC=t" "${ORDER_OUT}" "custom.el observed active security-config hardening"
assert_contains "CUSTOM_AFTER_UI=t" "${ORDER_OUT}" "custom.el ran after modular load.d files"

# Verify strict end-of-string regex in emacs.symlink (\\.el\\' not \\.el$)
STRICT_EL_REGEX="\"\\\\.el\\\\'\""
if grep -Fq "${STRICT_EL_REGEX}" "${PROJECT_ROOT}/emacs/emacs.symlink" && ! grep -Fq '"\\.el$"' "${PROJECT_ROOT}/emacs/emacs.symlink"; then
  pass "emacs.symlink uses strict end-of-string regex \\.el\\' (not \\.el$)"
else
  fail "emacs.symlink load.d regex" "expected \\\\.el\\\\' and absence of \\\\.el$"
fi

# Fail-closed test: removing security-config.el in an isolated copy must fail startup non-zero
MISSING_SEC_HOME="${SANDBOX_HOME}/missing_sec_home"
mkdir -p "${MISSING_SEC_HOME}"
cp "${PROJECT_ROOT}/emacs/emacs.symlink" "${MISSING_SEC_HOME}/.emacs"
cp -R "${PROJECT_ROOT}/emacs/emacs.d.symlink" "${MISSING_SEC_HOME}/.emacs.d"
rm -f "${MISSING_SEC_HOME}/.emacs.d/load.d/security-config.el"

if MISSING_OUT=$(env -u XDG_RUNTIME_DIR \
  HOME="${MISSING_SEC_HOME}" \
  XDG_STATE_HOME="${MISSING_SEC_HOME}/state" \
  emacs -Q --batch \
    -l "${MISSING_SEC_HOME}/.emacs.d/early-init.el" \
    -l "${MISSING_SEC_HOME}/.emacs" 2>&1); then
  MISSING_RC=0
else
  MISSING_RC=$?
fi

assert_ne "0" "${MISSING_RC}" "Startup fails closed (non-zero) when security-config.el is missing"
assert_contains "security-config" "${MISSING_OUT}" "Failure diagnostics identify missing security-config"

# ------------------------------------------------------------------------------
# 3. SEC-005: Strict signature checking, signed NonGNU ELPA, priorities, pinning
# ------------------------------------------------------------------------------
info "3. SEC-005: Strict package signatures, NonGNU ELPA, priorities, pinning, no auto-ensure"

cat <<'EOF' > "${EVAL_SCRIPT}"
(let* ((has-gnu (equal (cdr (assoc "gnu" package-archives)) "https://elpa.gnu.org/packages/"))
       (has-nongnu (equal (cdr (assoc "nongnu" package-archives)) "https://elpa.nongnu.org/nongnu/"))
       (has-melpa-stable (equal (cdr (assoc "melpa-stable" package-archives)) "https://stable.melpa.org/packages/"))
       (all-https (let ((ok t))
                    (dolist (a package-archives ok)
                      (unless (string-prefix-p "https://" (cdr a))
                        (setq ok nil)))))
       (p-gnu (cdr (assoc "gnu" package-archive-priorities)))
       (p-nongnu (cdr (assoc "nongnu" package-archive-priorities)))
       (p-melpa (cdr (assoc "melpa-stable" package-archive-priorities)))
       (prio-ok (and (integerp p-gnu) (integerp p-nongnu) (integerp p-melpa)
                     (> p-gnu p-nongnu) (> p-nongnu p-melpa)))
       (pins-ok (and (equal (cdr (assoc 'auctex package-pinned-packages)) "gnu")
                     (equal (cdr (assoc 'projectile package-pinned-packages)) "nongnu")
                     (equal (cdr (assoc 'flycheck package-pinned-packages)) "nongnu")
                     (equal (cdr (assoc 'exec-path-from-shell package-pinned-packages)) "nongnu")
                     (equal (cdr (assoc 'monokai-theme package-pinned-packages)) "nongnu")
                     (equal (cdr (assoc 'rainbow-delimiters package-pinned-packages)) "nongnu")
                     (equal (cdr (assoc 'flycheck-color-mode-line package-pinned-packages)) "melpa-stable")
                     (equal (cdr (assoc 'flycheck-pos-tip package-pinned-packages)) "melpa-stable"))))
  (princ (format "PKG_SIG=%S\n" package-check-signature))
  (princ (format "TLS_OK=%S\n" (and gnutls-verify-error tls-checktrust (>= gnutls-min-prime-bits 2048) (eq network-security-level 'high))))
  (princ (format "ALWAYS_ENSURE=%S\n" use-package-always-ensure))
  (princ (format "ARCHIVES_OK=%S\n" (and has-gnu has-nongnu has-melpa-stable all-https)))
  (princ (format "PRIO_OK=%S\n" prio-ok))
  (princ (format "PINS_OK=%S\n" pins-ok))
  (princ (format "NO_LEGACY_ENSURE_FN=%S\n" (not (fboundp 'dotfiles-use-package-ensure))))
  (princ (format "INTERACTIVE_INSTALLER=%S\n" (commandp 'dotfiles-install-packages))))
EOF
if PKG_OUT=$(run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  PKG_RC=0
else
  PKG_RC=$?
fi

assert_exit_code 0 "${PKG_RC}" "Package policy inspection exited cleanly"
assert_contains "PKG_SIG=t" "${PKG_OUT}" "package-check-signature is strictly t (fails closed on unsigned)"
assert_contains "TLS_OK=t" "${PKG_OUT}" "TLS verification (gnutls-verify-error, tls-checktrust, 2048-bit, high) active"
assert_contains "ALWAYS_ENSURE=nil" "${PKG_OUT}" "use-package-always-ensure is nil (no silent startup installs)"
assert_contains "ARCHIVES_OK=t" "${PKG_OUT}" "package-archives includes signed gnu + nongnu + melpa-stable over HTTPS"
assert_contains "PRIO_OK=t" "${PKG_OUT}" "package-archive-priorities prioritizes gnu > nongnu > melpa-stable"
assert_contains "PINS_OK=t" "${PKG_OUT}" "package-pinned-packages pins all core packages to expected archives"
assert_contains "NO_LEGACY_ENSURE_FN=t" "${PKG_OUT}" "Legacy dotfiles-use-package-ensure handler removed"
assert_contains "INTERACTIVE_INSTALLER=t" "${PKG_OUT}" "Explicit interactive dotfiles-install-packages command available"

if grep -q "ignore-errors.*package-refresh-contents" "${PROJECT_ROOT}/emacs/emacs.d.symlink/config/0package-config.el"; then
  fail "0package-config.el refresh check" "found ignore-errors around package-refresh-contents"
else
  pass "0package-config.el does not swallow package-refresh-contents errors"
fi

# ------------------------------------------------------------------------------
# 4. SEC-002: Flycheck never activates on untrusted/Elisp buffers; linters disabled
# ------------------------------------------------------------------------------
info "4. SEC-002: Flycheck gated on trusted-content-p, excludes Elisp, disables RCE checkers"

UNTRUSTED_EL="${SANDBOX_HOME}/untrusted_payload.el"
RCE_MARKER="${SANDBOX_HOME}/rce_triggered"
cat <<EOF > "${UNTRUSTED_EL}"
(eval-when-compile
  (write-region "pwned" nil "${RCE_MARKER}"))
(defun benign-fn () 42)
EOF

cat <<'EOF' > "${EVAL_SCRIPT}"
(require 'cl-lib)
(let ((buf (find-file-noselect (getenv "TEST_EL"))))
  (with-current-buffer buf
    (princ (format "MAJOR_MODE=%S\n" major-mode))
    (princ (format "FLYCHECK_ACTIVE=%S\n" (bound-and-true-p flycheck-mode))))
  (kill-buffer buf))
;; Even if Emacs 30 trusted-content-p returns t, emacs-lisp-mode and
;; lisp-interaction-mode must still be excluded from flycheck-mode.
(let ((invoked nil))
  (cl-letf (((symbol-function 'trusted-content-p) (lambda () t))
            ((symbol-function 'flycheck-mode) (lambda (&optional _arg) (setq invoked t))))
    (with-temp-buffer
      (emacs-lisp-mode))
    (with-temp-buffer
      (lisp-interaction-mode)))
  (princ (format "ELISP_EXCLUDED_EVEN_TRUSTED=%S\n" (not invoked))))
(let ((disabled (bound-and-true-p flycheck-disabled-checkers)))
  (princ (format "DISABLED_OK=%S\n"
                 (and (memq 'emacs-lisp disabled)
                      (memq 'emacs-lisp-checkdoc disabled)
                      (memq 'perl disabled)
                      (memq 'python-pylint disabled)
                      (memq 'python-mypy disabled)
                      (memq 'javascript-eslint disabled)
                      t))))
EOF
if FLY_OUT=$(TEST_EL="${UNTRUSTED_EL}" run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  FLY_RC=0
else
  FLY_RC=$?
fi

assert_exit_code 0 "${FLY_RC}" "Opening untrusted .el buffer succeeded cleanly"
assert_contains "MAJOR_MODE=emacs-lisp-mode" "${FLY_OUT}" "Temp .el buffer entered emacs-lisp-mode"
assert_contains "FLYCHECK_ACTIVE=nil" "${FLY_OUT}" "flycheck-mode did NOT activate on untrusted .el buffer"
assert_contains "ELISP_EXCLUDED_EVEN_TRUSTED=t" "${FLY_OUT}" "emacs-lisp-mode and lisp-interaction-mode excluded even when trusted-content-p is t"
assert_contains "DISABLED_OK=t" "${FLY_OUT}" "flycheck-disabled-checkers disables emacs-lisp, checkdoc, perl, pylint, mypy, eslint"
if [[ ! -e "${RCE_MARKER}" ]]; then
  pass "Untrusted eval-when-compile payload was NOT executed"
else
  fail "Untrusted eval-when-compile payload" "RCE marker file was created"
fi

# ------------------------------------------------------------------------------
# 5. SEC-003 & SEC-046: AUCTeX safe defaults, built-in displayline, latexmk -norc
# ------------------------------------------------------------------------------
info "5. SEC-003 & SEC-046: AUCTeX auto/style load disabled & no unquoted macOS viewer"

cat <<'EOF' > "${EVAL_SCRIPT}"
(princ (format "TEX_AUTO_LOCAL_BOUND=%S VAL=%S\n" (boundp 'TeX-auto-local) (bound-and-true-p TeX-auto-local)))
(princ (format "TEX_STYLE_LOCAL_BOUND=%S VAL=%S\n" (boundp 'TeX-style-local) (bound-and-true-p TeX-style-local)))
(princ (format "TEX_PARSE_SELF_BOUND=%S VAL=%S\n" (boundp 'TeX-parse-self) (bound-and-true-p TeX-parse-self)))
(princ (format "TEX_AUTO_SAVE_BOUND=%S VAL=%S\n" (boundp 'TeX-auto-save) (bound-and-true-p TeX-auto-save)))
(let ((system-type 'darwin)
      (TeX-view-program-selection nil)
      (TeX-view-program-list nil))
  (load (expand-file-name "load.d/latex-config" user-emacs-directory) nil t)
  (princ (format "DARWIN_VIEWER=%S\n" TeX-view-program-selection))
  (princ (format "DARWIN_CUSTOM_LIST=%S\n" TeX-view-program-list)))
EOF
if TEX_OUT=$(run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  TEX_RC=0
else
  TEX_RC=$?
fi

assert_exit_code 0 "${TEX_RC}" "AUCTeX config check exited cleanly"
assert_contains "TEX_AUTO_LOCAL_BOUND=t VAL=nil" "${TEX_OUT}" "TeX-auto-local is explicitly nil"
assert_contains "TEX_STYLE_LOCAL_BOUND=t VAL=nil" "${TEX_OUT}" "TeX-style-local is explicitly nil"
assert_contains "TEX_PARSE_SELF_BOUND=t VAL=nil" "${TEX_OUT}" "TeX-parse-self is explicitly nil"
assert_contains "TEX_AUTO_SAVE_BOUND=t VAL=nil" "${TEX_OUT}" "TeX-auto-save is explicitly nil"
assert_contains 'DARWIN_VIEWER=((output-pdf "displayline"))' "${TEX_OUT}" "macOS uses AUCTeX built-in displayline viewer"
assert_contains "DARWIN_CUSTOM_LIST=nil" "${TEX_OUT}" "No custom TeX-view-program-list override on macOS"

LATEX_CFG="${PROJECT_ROOT}/emacs/emacs.d.symlink/load.d/latex-config.el"
if grep -Fq "displayline -b -g %n %o %b" "${LATEX_CFG}"; then
  fail "SEC-046 custom viewer check" "unquoted displayline -b -g %n %o %b override still present"
else
  pass "No unquoted displayline -b -g %n %o %b override in latex-config.el"
fi
if grep -Fq -- "-norc" "${LATEX_CFG}"; then
  pass "auctex-latexmk configuration passes -norc to ignore untrusted repo .latexmkrc"
else
  fail "SEC-003 latexmk -norc check" "missing -norc in latex-config.el"
fi

# ------------------------------------------------------------------------------
# 6. SEC-004: pipenv auto-activation & Projectile switch hook removed
# ------------------------------------------------------------------------------
info "6. SEC-004: pipenv auto-activation removed and PIPENV_DONT_LOAD_ENV=1"

cat <<'EOF' > "${EVAL_SCRIPT}"
(princ (format "PIPENV_PROJ_BOUND=%S VAL=%S\n"
               (boundp 'pipenv-with-projectile)
               (bound-and-true-p pipenv-with-projectile)))
(princ (format "PIPENV_DONT_LOAD_ENV=%s\n" (or (getenv "PIPENV_DONT_LOAD_ENV") "")))
(princ (format "PY_HOOK_CLEAN=%S\n"
               (and (not (memq 'pipenv-mode (bound-and-true-p python-mode-hook)))
                    (not (memq 'pipenv-mode (bound-and-true-p python-ts-mode-hook))))))
EOF
if PY_OUT=$(run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  PY_RC=0
else
  PY_RC=$?
fi

assert_exit_code 0 "${PY_RC}" "Python config check exited cleanly"
assert_contains "PIPENV_PROJ_BOUND=t VAL=nil" "${PY_OUT}" "pipenv-with-projectile is explicitly nil"
assert_contains "PIPENV_DONT_LOAD_ENV=1" "${PY_OUT}" "PIPENV_DONT_LOAD_ENV is set to 1"
assert_contains "PY_HOOK_CLEAN=t" "${PY_OUT}" "pipenv-mode is not attached to python-mode or python-ts-mode hooks"

PY_CFG="${PROJECT_ROOT}/emacs/emacs.d.symlink/load.d/python-config.el"
if grep -Fq "pipenv-projectile-after-switch-extended" "${PY_CFG}"; then
  fail "SEC-004 pipenv switch check" "pipenv-projectile-after-switch-extended still present in python-config.el"
else
  pass "pipenv-projectile-after-switch-extended absent from python-config.el"
fi

# ------------------------------------------------------------------------------
# 7. SEC-019: No (load-theme 'monokai t) NO-CONFIRM bypass & no :ensure t
# ------------------------------------------------------------------------------
info "7. SEC-019: No (load-theme 'monokai t) bypass and no :ensure t in owned configs"

if grep -R -E "\\(load-theme[[:space:]]+'monokai[[:space:]]+t\\)" "${PROJECT_ROOT}/emacs" >/dev/null 2>&1; then
  fail "SEC-019 theme confirmation bypass" "found (load-theme 'monokai t) in emacs/"
else
  pass "No (load-theme 'monokai t) NO-CONFIRM=t bypass exists in emacs/"
fi

if grep -E "\\(load-theme[[:space:]]+[^)]+[[:space:]]+t\\)" "${PROJECT_ROOT}/emacs/emacs.d.symlink/load.d/ui-config.el" >/dev/null 2>&1; then
  fail "SEC-019 ui-config load-theme" "found load-theme with NO-CONFIRM=t in ui-config.el"
else
  pass "ui-config.el never passes NO-CONFIRM=t to load-theme"
fi

ENSURE_T_FILES=(
  "emacs/emacs.d.symlink/config/0package-config.el"
  "emacs/emacs.d.symlink/load.d/behaviour-config.el"
  "emacs/emacs.d.symlink/load.d/checker-config.el"
  "emacs/emacs.d.symlink/load.d/latex-config.el"
  "emacs/emacs.d.symlink/load.d/python-config.el"
  "emacs/emacs.d.symlink/load.d/security-config.el"
  "emacs/emacs.d.symlink/load.d/ui-config.el"
)
ENSURE_T_HITS=0
for rel in "${ENSURE_T_FILES[@]}"; do
  if grep -E ":ensure[[:space:]]+t\\b" "${PROJECT_ROOT}/${rel}" >/dev/null 2>&1; then
    fail "No :ensure t in ${rel}" "found :ensure t"
    ENSURE_T_HITS=$((ENSURE_T_HITS + 1))
  fi
done
if [[ "${ENSURE_T_HITS}" -eq 0 ]]; then
  pass "Zero :ensure t directives across all hardened Emacs config files"
fi

# ------------------------------------------------------------------------------
# 8. SEC-021: Backup & auto-save exclusions for sensitive & TRAMP paths
# ------------------------------------------------------------------------------
info "8. SEC-021: Backup predicate and find-file-hook auto-save disabling"

NORMAL_FILE="${SANDBOX_HOME}/notes.txt"
printf 'hello notes\n' > "${NORMAL_FILE}"

cat <<'EOF' > "${EVAL_SCRIPT}"
(run-hooks 'after-init-hook)
(princ (format "TRAMP_BACKUP_NIL=%S\n" (null tramp-backup-directory-alist)))
(princ (format "TRAMP_AUTOSAVE_NIL=%S\n" (null tramp-auto-save-directory)))
(princ (format "HOOK_REGISTERED=%S\n"
               (not (null (memq #'dotfiles-disable-auto-save-for-sensitive-file find-file-hook)))))
(let* ((home (getenv "SANDBOX_HOME"))
       (sensitive-paths
        (list "/sudo:root@localhost:/etc/shadow"
              "/ssh:prod:/etc/secret"
              "~/.env"
              "~/.env.local"
              "~/.ssh/id_ed25519"
              (expand-file-name "secret.age" home)
              (expand-file-name "cert.pem" home)
              (expand-file-name "private.key" home)
              (expand-file-name ".netrc" home)
              (expand-file-name ".authinfo" home)
              "/dev/shm/x"
              "/private/tmp/x"
              "/tmp/x"))
       (pred-failures nil)
       (autosave-failures nil)
       (offline-find-file-hook (remq #'auto-revert-find-file-function find-file-hook)))
  (dolist (p sensitive-paths)
    (when (funcall backup-enable-predicate p)
      (push p pred-failures))
    (with-temp-buffer
      (setq buffer-file-name p)
      (setq buffer-auto-save-file-name
            (concat (expand-file-name "auto-saves/" dotfiles-emacs-state-dir) "probe"))
      (let ((find-file-hook (if (string-match-p "\\`/[^/:]+:" p)
                                offline-find-file-hook
                              find-file-hook)))
        (run-hooks 'find-file-hook))
      (when buffer-auto-save-file-name
        (push p autosave-failures))))
  (princ (format "SENS_PRED_OK=%S BAD=%S\n" (null pred-failures) pred-failures))
  (princ (format "SENS_AUTOSAVE_OK=%S BAD=%S\n" (null autosave-failures) autosave-failures)))
(let ((normal (getenv "TEST_NORMAL_FILE")))
  (princ (format "NORMAL_PRED_OK=%S\n" (not (null (funcall backup-enable-predicate normal)))))
  (let ((buf (find-file-noselect normal)))
    (with-current-buffer buf
      (auto-save-mode 1)
      (run-hooks 'find-file-hook)
      (princ (format "NORMAL_AUTOSAVE_OK=%S\n"
                     (and (stringp buffer-auto-save-file-name)
                          (string-prefix-p
                           (expand-file-name "auto-saves/" dotfiles-emacs-state-dir)
                           (expand-file-name buffer-auto-save-file-name))))))
    (kill-buffer buf)))
EOF
if SENS_OUT=$(TEST_NORMAL_FILE="${NORMAL_FILE}" run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  SENS_RC=0
else
  SENS_RC=$?
fi

assert_exit_code 0 "${SENS_RC}" "Sensitive file backup/auto-save evaluation exited cleanly"
assert_contains "TRAMP_BACKUP_NIL=t" "${SENS_OUT}" "tramp-backup-directory-alist is nil"
assert_contains "TRAMP_AUTOSAVE_NIL=t" "${SENS_OUT}" "tramp-auto-save-directory is nil"
assert_contains "HOOK_REGISTERED=t" "${SENS_OUT}" "dotfiles-disable-auto-save-for-sensitive-file registered on find-file-hook"
assert_contains "SENS_PRED_OK=t" "${SENS_OUT}" "backup-enable-predicate returns nil for all TRAMP & sensitive paths"
assert_contains "SENS_AUTOSAVE_OK=t" "${SENS_OUT}" "find-file-hook disables auto-save-mode for all TRAMP & sensitive paths"
assert_contains "NORMAL_PRED_OK=t" "${SENS_OUT}" "backup-enable-predicate returns non-nil for normal file ${SANDBOX_HOME}/notes.txt"
assert_contains "NORMAL_AUTOSAVE_OK=t" "${SENS_OUT}" "Normal file retains auto-save redirected into private auto-saves/"

# ------------------------------------------------------------------------------
# 9. SEC-043: server-socket-dir outside /tmp with 0700 when XDG_RUNTIME_DIR unset
# ------------------------------------------------------------------------------
info "9. SEC-043: server-socket-dir isolated in state dir (not /tmp) with mode 0700"

cat <<'EOF' > "${EVAL_SCRIPT}"
(princ (format "SERVER_TCP=%S\n" server-use-tcp))
(princ (format "SERVER_SOCKET_DIR=%s\n" server-socket-dir))
(princ (format "IN_STATE_DIR=%S\n"
               (string-prefix-p (expand-file-name dotfiles-emacs-state-dir)
                                (expand-file-name server-socket-dir))))
(princ (format "NOT_IN_TMP=%S\n"
               (not (string-prefix-p "/tmp/" (expand-file-name server-socket-dir)))))
EOF
if SRV_OUT=$(run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  SRV_RC=0
else
  SRV_RC=$?
fi

assert_exit_code 0 "${SRV_RC}" "Server socket isolation check exited cleanly"
assert_contains "SERVER_TCP=nil" "${SRV_OUT}" "server-use-tcp is nil"
assert_contains "IN_STATE_DIR=t" "${SRV_OUT}" "server-socket-dir lives inside dotfiles-emacs-state-dir when XDG_RUNTIME_DIR is unset"
assert_contains "NOT_IN_TMP=t" "${SRV_OUT}" "server-socket-dir is NOT in /tmp"

SERVER_SOCK_PATH="${STATE_HOME}/emacs/server"
assert_dir_exists "${SERVER_SOCK_PATH}" "server-socket-dir created on disk"
srv_mode="$(get_mode "${SERVER_SOCK_PATH}" || echo "ERR")"
assert_eq "700" "${srv_mode}" "server-socket-dir has strict 0700 permissions"

# ------------------------------------------------------------------------------
# 10. SEC-044: file-name-handler-alist restored in after-init-hook via merge
# ------------------------------------------------------------------------------
info "10. SEC-044: file-name-handler-alist restored in after-init-hook and merges custom handlers"

cat <<'EOF' > "${EVAL_SCRIPT}"
(let ((custom-entry (cons "\\`dotfiles-test-scheme://" #'ignore)))
  (push custom-entry file-name-handler-alist)
  (let ((before-has-epa (rassq 'epa-file-handler file-name-handler-alist)))
    (run-hooks 'after-init-hook)
    (let ((after-non-nil (not (null file-name-handler-alist)))
          (has-custom (not (null (member custom-entry file-name-handler-alist))))
          (has-defaults (let ((ok t))
                          (dolist (d default-file-name-handler-alist ok)
                            (unless (member d file-name-handler-alist)
                              (setq ok nil)))))
          (gc-still-high (= gc-cons-threshold most-positive-fixnum)))
      (run-hooks 'emacs-startup-hook)
      (let ((gc-restored (= gc-cons-threshold 800000)))
        (princ (format "BEFORE_HAS_EPA=%S\n" (not (null before-has-epa))))
        (princ (format "AFTER_INIT_NON_NIL=%S\n" after-non-nil))
        (princ (format "MERGED_CUSTOM=%S\n" has-custom))
        (princ (format "RESTORED_ALL_DEFAULTS=%S\n" has-defaults))
        (princ (format "GC_STILL_HIGH_BEFORE_STARTUP=%S\n" gc-still-high))
        (princ (format "GC_RESTORED_ON_STARTUP=%S\n" gc-restored))))))
EOF
if HANDLER_OUT=$(run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  HANDLER_RC=0
else
  HANDLER_RC=$?
fi

assert_exit_code 0 "${HANDLER_RC}" "file-name-handler-alist lifecycle check exited cleanly"
assert_contains "BEFORE_HAS_EPA=nil" "${HANDLER_OUT}" "file-name-handler-alist remains deferred during init"
assert_contains "AFTER_INIT_NON_NIL=t" "${HANDLER_OUT}" "file-name-handler-alist restored in after-init-hook (before emacs-startup-hook)"
assert_contains "MERGED_CUSTOM=t" "${HANDLER_OUT}" "file-name-handler-alist merge preserves custom handlers registered during init"
assert_contains "RESTORED_ALL_DEFAULTS=t" "${HANDLER_OUT}" "file-name-handler-alist restores all default handlers (including epa/tramp)"
assert_contains "GC_STILL_HIGH_BEFORE_STARTUP=t" "${HANDLER_OUT}" "GC threshold restoration remains deferred until emacs-startup-hook"
assert_contains "GC_RESTORED_ON_STARTUP=t" "${HANDLER_OUT}" "GC threshold restored to 800000 in emacs-startup-hook"

# ------------------------------------------------------------------------------
# 11. SEC-045: EasyPG pinentry mode 'ask and short password-cache-expiry <= 16
# ------------------------------------------------------------------------------
info "11. SEC-045: EasyPG external pinentry ('ask) and password-cache-expiry <= 16"

cat <<'EOF' > "${EVAL_SCRIPT}"
(princ (format "EPG_PINENTRY=%S\n" epg-pinentry-mode))
(princ (format "PW_EXPIRY_OK=%S VAL=%S\n"
               (and (integerp password-cache-expiry)
                    (> password-cache-expiry 0)
                    (<= password-cache-expiry 16))
               password-cache-expiry))
(princ (format "AUTH_SOURCES=%S\n" auth-sources))
(princ (format "EPA_INHIBIT_AUTOSAVE=%S\n" epa-file-inhibit-auto-save))
EOF
if EPG_OUT=$(run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  EPG_RC=0
else
  EPG_RC=$?
fi

assert_exit_code 0 "${EPG_RC}" "EasyPG hardening check exited cleanly"
assert_contains "EPG_PINENTRY=ask" "${EPG_OUT}" "epg-pinentry-mode is 'ask (not 'loopback)"
assert_contains "PW_EXPIRY_OK=t" "${EPG_OUT}" "password-cache-expiry is <= 16 seconds"
assert_contains 'AUTH_SOURCES=("~/.authinfo.gpg")' "${EPG_OUT}" "auth-sources restricted to ~/.authinfo.gpg"
assert_contains "EPA_INHIBIT_AUTOSAVE=t" "${EPG_OUT}" "epa-file-inhibit-auto-save is t"

# ------------------------------------------------------------------------------
# Summary
# ------------------------------------------------------------------------------
TIER_END=$(get_time_ns)
TIER_DURATION=$(calc_duration_ms "${TIER_START}" "${TIER_END}")
tier_summary "${TIER_NAME}" "${SLA_MS}" "${TIER_DURATION}"

if [[ "${TIER_FAILED}" -gt 0 ]]; then
  exit 1
fi
exit 0
