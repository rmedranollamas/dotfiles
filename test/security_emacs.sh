#!/usr/bin/env bash
# -*- mode: sh -*-
# ==============================================================================
# security_emacs.sh - Empirical Emacs security & behavioral regression tests
# Covers: SEC-002, SEC-003, SEC-004, SEC-005, SEC-019, SEC-020, SEC-021,
#         SEC-022, SEC-043, SEC-044, SEC-045, SEC-046 + behavioral module tests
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
  skip "Emacs behavioral & security suite" "emacs binary not found in PATH"
  enforce_no_skips_in_ci
  TIER_END=$(get_time_ns)
  TIER_DURATION=$(calc_duration_ms "${TIER_START}" "${TIER_END}")
  tier_summary "${TIER_NAME}" "${SLA_MS}" "${TIER_DURATION}"
  if [[ "${TIER_FAILED}" -gt 0 ]]; then
    exit 1
  fi
  exit 0
fi

# Create an isolated sandbox HOME outside /tmp so normal-backup-enable-predicate
# and ^/(private/)?tmp/ exclusions do not mask tests for ~/.env, ~/.ssh, or notes.txt.
if [[ -d /var/tmp && -w /var/tmp ]]; then
  SANDBOX_BASE="$(mktemp -d /var/tmp/dotfiles_emacs_sec_XXXXXX)"
else
  SANDBOX_BASE="$(mktemp -d)"
fi
trap 'if [[ -n "${SANDBOX_BASE:-}" && -d "${SANDBOX_BASE}" ]]; then rm -rf "${SANDBOX_BASE}"; fi' EXIT

make_sandbox_home "${SANDBOX_BASE}"
STATE_HOME="${SANDBOX_XDG_STATE_HOME}"
ln -s "${PROJECT_ROOT}/emacs/emacs.symlink" "${SANDBOX_HOME}/.emacs"
ln -s "${PROJECT_ROOT}/emacs/emacs.d.symlink" "${SANDBOX_HOME}/.emacs.d"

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
  assert_file_mode "${priv_dir}" "700" "Private state directory has 0700 mode: ${priv_dir#"${SANDBOX_HOME}/"}"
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

assert_nonzero "${MISSING_RC}" "Startup fails closed (non-zero) when security-config.el is missing"
assert_contains "security-config" "${MISSING_OUT}" "Failure diagnostics identify missing security-config"

# ------------------------------------------------------------------------------
# 3. SEC-005 & 0package-config.el: Package security, offline init, projectile
# ------------------------------------------------------------------------------
info "3. SEC-005 & 0package-config.el: Package security, error propagation, projectile wiring"

STUB_PROJ_DIR="${SANDBOX_HOME}/stub_proj_elisp"
mkdir -p "${STUB_PROJ_DIR}"
cat <<'EOF' > "${STUB_PROJ_DIR}/projectile.el"
(defvar projectile-enable-caching nil)
(defvar projectile-mode-map (make-sparse-keymap))
(defvar projectile-command-map (make-sparse-keymap))
(define-minor-mode projectile-mode "Stub projectile mode." :global t)
(provide 'projectile)
EOF

cat <<'EOF' > "${EVAL_SCRIPT}"
(require 'cl-lib)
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

;; Behavioral: dotfiles-install-packages must NOT swallow package-refresh-contents errors
(let ((caught-err nil))
  (cl-letf (((symbol-function 'package-refresh-contents)
             (lambda (&optional _async) (error "simulated offline refresh failure"))))
    (condition-case err
        (dotfiles-install-packages)
      (error (setq caught-err (error-message-string err)))))
  (princ (format "INSTALL_FAIL_CLOSED=%S\n" (equal caught-err "simulated offline refresh failure"))))

;; Behavioral: dotfiles-maybe-enable-projectile is a safe no-op when absent
(let ((called-absent nil))
  (cl-letf (((symbol-function 'locate-library) (lambda (&rest _) nil))
            ((symbol-function 'projectile-mode) (lambda (&optional _arg) (setq called-absent t))))
    (dotfiles-maybe-enable-projectile))
  (princ (format "PROJ_ABSENT_NOOP=%S\n" (not called-absent))))

;; Behavioral: when projectile is installed/loaded, maybe-enable activates it and :config/:bind take effect
(add-to-list 'load-path (getenv "STUB_PROJ_DIR"))
(autoload 'projectile-mode "projectile" nil t)
(dotfiles-maybe-enable-projectile)
(princ (format "PROJ_LOADED_ACTIVE=%S\n" (bound-and-true-p projectile-mode)))
(princ (format "PROJ_CACHING=%S\n" (bound-and-true-p projectile-enable-caching)))
(princ (format "PROJ_KEYBIND=%S\n" (lookup-key projectile-mode-map (kbd "C-c p"))))
EOF
if PKG_OUT=$(STUB_PROJ_DIR="${STUB_PROJ_DIR}" run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  PKG_RC=0
else
  PKG_RC=$?
fi

assert_exit_code 0 "${PKG_RC}" "Package policy & 0package-config behavioral checks exited cleanly"
assert_contains "PKG_SIG=t" "${PKG_OUT}" "package-check-signature is strictly t (fails closed on unsigned)"
assert_contains "TLS_OK=t" "${PKG_OUT}" "TLS verification (gnutls-verify-error, tls-checktrust, 2048-bit, high) active"
assert_contains "ALWAYS_ENSURE=nil" "${PKG_OUT}" "use-package-always-ensure is nil (no silent startup installs)"
assert_contains "ARCHIVES_OK=t" "${PKG_OUT}" "package-archives includes signed gnu + nongnu + melpa-stable over HTTPS"
assert_contains "PRIO_OK=t" "${PKG_OUT}" "package-archive-priorities prioritizes gnu > nongnu > melpa-stable"
assert_contains "PINS_OK=t" "${PKG_OUT}" "package-pinned-packages pins all core packages to expected archives"
assert_contains "NO_LEGACY_ENSURE_FN=t" "${PKG_OUT}" "Legacy dotfiles-use-package-ensure handler removed"
assert_contains "INTERACTIVE_INSTALLER=t" "${PKG_OUT}" "Explicit interactive dotfiles-install-packages command available"
assert_contains "INSTALL_FAIL_CLOSED=t" "${PKG_OUT}" "dotfiles-install-packages propagates package-refresh-contents errors (fail-closed)"
assert_contains "PROJ_ABSENT_NOOP=t" "${PKG_OUT}" "dotfiles-maybe-enable-projectile is a no-op when projectile is absent"
assert_contains "PROJ_LOADED_ACTIVE=t" "${PKG_OUT}" "dotfiles-maybe-enable-projectile enables projectile-mode when installed"
assert_contains "PROJ_CACHING=t" "${PKG_OUT}" "0package-config :config sets projectile-enable-caching to t"
assert_contains "PROJ_KEYBIND=projectile-command-map" "${PKG_OUT}" "0package-config binds C-c p to projectile-command-map"

if grep -q "ignore-errors.*package-refresh-contents" "${PROJECT_ROOT}/emacs/emacs.d.symlink/config/0package-config.el"; then
  fail "0package-config.el refresh check" "found ignore-errors around package-refresh-contents"
else
  pass "0package-config.el does not swallow package-refresh-contents errors"
fi

# ------------------------------------------------------------------------------
# 4. SEC-002 & checker-config.el: Flycheck gating & untrusted Elisp protection
# ------------------------------------------------------------------------------
info "4. SEC-002 & checker-config.el: Flycheck trusted-content-p gating & Elisp exclusion"

UNTRUSTED_EL="${SANDBOX_HOME}/untrusted_payload.el"
RCE_MARKER="${SANDBOX_HOME}/rce_triggered"
cat <<EOF > "${UNTRUSTED_EL}"
(eval-when-compile
  (write-region "pwned" nil "${RCE_MARKER}"))
(defun benign-fn () 42)
EOF

STUB_CHECKER_DIR="${SANDBOX_HOME}/stub_checker_elisp"
mkdir -p "${STUB_CHECKER_DIR}"
cat <<'EOF' > "${STUB_CHECKER_DIR}/flycheck.el"
(defvar flycheck-disabled-checkers nil)
(define-minor-mode flycheck-mode "Stub flycheck mode." :lighter " FC")
(provide 'flycheck)
EOF
cat <<'EOF' > "${STUB_CHECKER_DIR}/flycheck-color-mode-line.el"
(define-minor-mode flycheck-color-mode-line-mode "Stub." :lighter "")
(provide 'flycheck-color-mode-line)
EOF
cat <<'EOF' > "${STUB_CHECKER_DIR}/flycheck-pos-tip.el"
(define-minor-mode flycheck-pos-tip-mode "Stub." :lighter "")
(provide 'flycheck-pos-tip)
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
            ((symbol-function 'locate-library) (lambda (lib &rest _) (when (equal lib "flycheck") "/stub/flycheck.el")))
            ((symbol-function 'flycheck-mode) (lambda (&optional _arg) (setq invoked t))))
    (with-temp-buffer
      (emacs-lisp-mode))
    (with-temp-buffer
      (lisp-interaction-mode)))
  (princ (format "ELISP_EXCLUDED_EVEN_TRUSTED=%S\n" (not invoked))))

;; Behavioral: non-Elisp prog-mode when trusted-content-p is nil or unbound must NOT activate flycheck
(let ((invoked-nil nil)
      (invoked-unbound nil))
  (cl-letf (((symbol-function 'locate-library) (lambda (lib &rest _) (when (equal lib "flycheck") "/stub/flycheck.el")))
            ((symbol-function 'flycheck-mode) (lambda (&optional _arg) (setq invoked-unbound t))))
    (with-temp-buffer
      (prog-mode)))
  (cl-letf (((symbol-function 'trusted-content-p) (lambda () nil))
            ((symbol-function 'locate-library) (lambda (lib &rest _) (when (equal lib "flycheck") "/stub/flycheck.el")))
            ((symbol-function 'flycheck-mode) (lambda (&optional _arg) (setq invoked-nil t))))
    (with-temp-buffer
      (prog-mode)))
  (princ (format "PROG_UNBOUND_BLOCKED=%S\n" (not invoked-unbound)))
  (princ (format "PROG_UNTRUSTED_BLOCKED=%S\n" (not invoked-nil))))

;; Behavioral: non-Elisp prog-mode when trusted-content-p returns t AND flycheck present DOES activate
(let ((invoked-arg nil))
  (cl-letf (((symbol-function 'trusted-content-p) (lambda () t))
            ((symbol-function 'locate-library) (lambda (lib &rest _) (when (equal lib "flycheck") "/stub/flycheck.el")))
            ((symbol-function 'flycheck-mode) (lambda (&optional arg) (setq invoked-arg arg))))
    (with-temp-buffer
      (prog-mode)))
  (princ (format "PROG_TRUSTED_ENABLED=%S\n" (eql invoked-arg 1))))

(let ((disabled (bound-and-true-p flycheck-disabled-checkers)))
  (princ (format "DISABLED_OK=%S\n"
                 (and (memq 'emacs-lisp disabled)
                      (memq 'emacs-lisp-checkdoc disabled)
                      (memq 'perl disabled)
                      (memq 'python-pylint disabled)
                      (memq 'python-mypy disabled)
                      (memq 'javascript-eslint disabled)
                      t))))

;; Behavioral: when flycheck + addons are on load-path, :config wires addons without losing disabled list
(add-to-list 'load-path (getenv "STUB_CHECKER_DIR"))
(load (expand-file-name "load.d/checker-config" user-emacs-directory) nil t)
(require 'flycheck)
(flycheck-mode 1)
(princ (format "ADDONS_WIRED=%S\n"
               (and (bound-and-true-p flycheck-color-mode-line-mode)
                    (bound-and-true-p flycheck-pos-tip-mode)
                    (not (null (memq 'python-pylint flycheck-disabled-checkers))))))
EOF
if FLY_OUT=$(TEST_EL="${UNTRUSTED_EL}" STUB_CHECKER_DIR="${STUB_CHECKER_DIR}" run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  FLY_RC=0
else
  FLY_RC=$?
fi

assert_exit_code 0 "${FLY_RC}" "Opening untrusted .el buffer & checker-config behavioral tests exited cleanly"
assert_contains "MAJOR_MODE=emacs-lisp-mode" "${FLY_OUT}" "Temp .el buffer entered emacs-lisp-mode"
assert_contains "FLYCHECK_ACTIVE=nil" "${FLY_OUT}" "flycheck-mode did NOT activate on untrusted .el buffer"
assert_contains "ELISP_EXCLUDED_EVEN_TRUSTED=t" "${FLY_OUT}" "emacs-lisp-mode and lisp-interaction-mode excluded even when trusted-content-p is t"
assert_contains "PROG_UNBOUND_BLOCKED=t" "${FLY_OUT}" "prog-mode does NOT activate flycheck when trusted-content-p is unbound"
assert_contains "PROG_UNTRUSTED_BLOCKED=t" "${FLY_OUT}" "prog-mode does NOT activate flycheck when trusted-content-p returns nil"
assert_contains "PROG_TRUSTED_ENABLED=t" "${FLY_OUT}" "Non-Elisp prog-mode activates flycheck-mode when trusted-content-p returns t"
assert_contains "DISABLED_OK=t" "${FLY_OUT}" "flycheck-disabled-checkers disables emacs-lisp, checkdoc, perl, pylint, mypy, eslint"
assert_contains "ADDONS_WIRED=t" "${FLY_OUT}" "checker-config wires flycheck addons and preserves disabled checkers when installed"
assert_not_exists "${RCE_MARKER}" "Untrusted eval-when-compile payload was NOT executed"

# ------------------------------------------------------------------------------
# 5. SEC-003, SEC-046 & latex-config.el: AUCTeX, viewers, TeX-style-path, -norc
# ------------------------------------------------------------------------------
info "5. SEC-003, SEC-046 & latex-config.el: AUCTeX, Linux/Darwin viewers, TeX-style-path, latexmk -norc"

STUB_LATEX_DIR="${SANDBOX_HOME}/stub_latex_elisp"
mkdir -p "${STUB_LATEX_DIR}"
cat <<'EOF' > "${STUB_LATEX_DIR}/auctex.el"
(defvar TeX-style-path (list "auto" "style" "." "./local" "/usr/share/texmf/tex" nil))
(defvar TeX-command-list '(("TeX" "tex %t" TeX-run-TeX nil t)))
(provide 'auctex)
EOF
cat <<'EOF' > "${STUB_LATEX_DIR}/auctex-latexmk.el"
(defvar auctex-latexmk-inherit-TeX-PDF-mode nil)
(defun auctex-latexmk-setup ()
  (push '("LatexMk" "latexmk %t" TeX-run-TeX nil t) TeX-command-list))
(provide 'auctex-latexmk)
EOF

cat <<'EOF' > "${EVAL_SCRIPT}"
(require 'cl-lib)
(princ (format "TEX_AUTO_LOCAL_BOUND=%S VAL=%S\n" (boundp 'TeX-auto-local) (bound-and-true-p TeX-auto-local)))
(princ (format "TEX_STYLE_LOCAL_BOUND=%S VAL=%S\n" (boundp 'TeX-style-local) (bound-and-true-p TeX-style-local)))
(princ (format "TEX_PARSE_SELF_BOUND=%S VAL=%S\n" (boundp 'TeX-parse-self) (bound-and-true-p TeX-parse-self)))
(princ (format "TEX_AUTO_SAVE_BOUND=%S VAL=%S\n" (boundp 'TeX-auto-save) (bound-and-true-p TeX-auto-save)))
(princ (format "TEX_SYNCTEX=%S\n" (and (eq TeX-source-correlate-method 'synctex)
                                        (eq TeX-source-correlate-mode t)
                                        (null TeX-source-correlate-start-server)
                                        (eq TeX-PDF-mode t))))
(princ (format "TEX_ASSOC=%S\n" (eq (cdr (assoc "\\.tex\\'" auto-mode-alist)) 'latex-mode)))
(princ (format "LATEX_HOOKS=%S\n"
               (and (memq 'visual-line-mode (bound-and-true-p LaTeX-mode-hook))
                    (memq 'LaTeX-math-mode (bound-and-true-p LaTeX-mode-hook))
                    (memq 'turn-on-flyspell (bound-and-true-p LaTeX-mode-hook))
                    (memq 'TeX-source-correlate-mode (bound-and-true-p LaTeX-mode-hook))
                    t)))

;; Darwin viewer
(let ((system-type 'darwin)
      (TeX-view-program-selection nil)
      (TeX-view-program-list nil))
  (load (expand-file-name "load.d/latex-config" user-emacs-directory) nil t)
  (princ (format "DARWIN_VIEWER=%S\n" TeX-view-program-selection))
  (princ (format "DARWIN_CUSTOM_LIST=%S\n" TeX-view-program-list)))

;; Linux viewer: xdg-open fallback, Evince, and PDF Tools branches
(let ((system-type 'gnu/linux)
      (TeX-view-program-selection nil))
  (cl-letf (((symbol-function 'executable-find) (lambda (&rest _) nil)))
    (let ((orig-pdf (symbol-function 'pdf-tools-install)))
      (fmakunbound 'pdf-tools-install)
      (unwind-protect
          (progn
            (load (expand-file-name "load.d/latex-config" user-emacs-directory) nil t)
            (princ (format "LINUX_XDG=%S\n" TeX-view-program-selection)))
        (when orig-pdf (fset 'pdf-tools-install orig-pdf)))))
  (cl-letf (((symbol-function 'executable-find)
             (lambda (cmd &rest _) (when (equal cmd "evince") "/usr/bin/evince"))))
    (let ((orig-pdf (symbol-function 'pdf-tools-install)))
      (fmakunbound 'pdf-tools-install)
      (unwind-protect
          (progn
            (load (expand-file-name "load.d/latex-config" user-emacs-directory) nil t)
            (princ (format "LINUX_EVINCE=%S\n" TeX-view-program-selection)))
        (when orig-pdf (fset 'pdf-tools-install orig-pdf)))))
  (cl-letf (((symbol-function 'pdf-tools-install) (lambda () nil)))
    (load (expand-file-name "load.d/latex-config" user-emacs-directory) nil t)
    (princ (format "LINUX_PDFTOOLS=%S\n" TeX-view-program-selection))))

;; Behavioral: TeX-style-path relative-dir filtering & auctex-latexmk -norc injection
(add-to-list 'load-path (getenv "STUB_LATEX_DIR"))
(load (expand-file-name "load.d/latex-config" user-emacs-directory) nil t)
(require 'auctex)
(princ (format "TEX_STYLE_PATH_FILTERED=%S\n" TeX-style-path))
(princ (format "LATEXMK_CMD=%S\n" (cadr (assoc "LatexMk" TeX-command-list))))
(princ (format "LATEXMK_INHERIT=%S\n" (bound-and-true-p auctex-latexmk-inherit-TeX-PDF-mode)))
EOF
if TEX_OUT=$(STUB_LATEX_DIR="${STUB_LATEX_DIR}" run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  TEX_RC=0
else
  TEX_RC=$?
fi

assert_exit_code 0 "${TEX_RC}" "AUCTeX & latex-config behavioral checks exited cleanly"
assert_contains "TEX_AUTO_LOCAL_BOUND=t VAL=nil" "${TEX_OUT}" "TeX-auto-local is explicitly nil"
assert_contains "TEX_STYLE_LOCAL_BOUND=t VAL=nil" "${TEX_OUT}" "TeX-style-local is explicitly nil"
assert_contains "TEX_PARSE_SELF_BOUND=t VAL=nil" "${TEX_OUT}" "TeX-parse-self is explicitly nil"
assert_contains "TEX_AUTO_SAVE_BOUND=t VAL=nil" "${TEX_OUT}" "TeX-auto-save is explicitly nil"
assert_contains "TEX_SYNCTEX=t" "${TEX_OUT}" "AUCTeX enables PDF mode + synctex without starting server"
assert_contains "TEX_ASSOC=t" "${TEX_OUT}" "auto-mode-alist maps .tex files to latex-mode"
assert_contains "LATEX_HOOKS=t" "${TEX_OUT}" "LaTeX-mode-hook registers visual-line, math, flyspell, source-correlate"
assert_contains 'DARWIN_VIEWER=((output-pdf "displayline"))' "${TEX_OUT}" "macOS uses AUCTeX built-in displayline viewer"
assert_contains "DARWIN_CUSTOM_LIST=nil" "${TEX_OUT}" "No custom TeX-view-program-list override on macOS"
assert_contains 'LINUX_XDG=((output-pdf "xdg-open"))' "${TEX_OUT}" "Linux falls back to xdg-open when pdf-tools and evince are absent"
assert_contains 'LINUX_EVINCE=((output-pdf "Evince"))' "${TEX_OUT}" "Linux selects Evince when evince binary is present"
assert_contains 'LINUX_PDFTOOLS=((output-pdf "PDF Tools"))' "${TEX_OUT}" "Linux prioritizes PDF Tools when pdf-tools-install is available"
assert_contains 'TEX_STYLE_PATH_FILTERED=("/usr/share/texmf/tex")' "${TEX_OUT}" "TeX-style-path strips relative paths (., auto, style, ./local) and nil"
assert_contains 'LATEXMK_CMD="latexmk -norc %t"' "${TEX_OUT}" "auctex-latexmk setup injects -norc into LatexMk command"
assert_contains "LATEXMK_INHERIT=t" "${TEX_OUT}" "auctex-latexmk-inherit-TeX-PDF-mode is t"

LATEX_CFG="${PROJECT_ROOT}/emacs/emacs.d.symlink/load.d/latex-config.el"
LATEX_CFG_CONTENT="$(cat "${LATEX_CFG}")"
assert_not_contains "displayline -b -g %n %o %b" "${LATEX_CFG_CONTENT}" "No unquoted displayline -b -g %n %o %b override in latex-config.el"
assert_not_contains "-shell-escape" "${LATEX_CFG_CONTENT}" "latex-config.el never enables -shell-escape"
assert_not_contains "-shell-escape" "${TEX_OUT}" "Runtime TeX command list never contains -shell-escape"
if grep -Fq -- "-norc" "${LATEX_CFG}"; then
  pass "auctex-latexmk configuration passes -norc to ignore untrusted repo .latexmkrc"
else
  fail "SEC-003 latexmk -norc check" "missing -norc in latex-config.el"
fi

# ------------------------------------------------------------------------------
# 6. SEC-004 & python-config.el: pipenv disabled, Eglot ruff server, Python hooks
# ------------------------------------------------------------------------------
info "6. SEC-004 & python-config.el: pipenv disabled, Eglot ruff server, python-mode hooks"

SANDBOX_PY="${SANDBOX_HOME}/sample_module.py"
printf 'def greet(name):\n    return f"hi {name}"\n' > "${SANDBOX_PY}"

cat <<'EOF' > "${EVAL_SCRIPT}"
(princ (format "PIPENV_PROJ_BOUND=%S VAL=%S\n"
               (boundp 'pipenv-with-projectile)
               (bound-and-true-p pipenv-with-projectile)))
(princ (format "PIPENV_DONT_LOAD_ENV=%s\n" (or (getenv "PIPENV_DONT_LOAD_ENV") "")))
(princ (format "PY_HOOK_CLEAN=%S\n"
               (and (not (memq 'pipenv-mode (bound-and-true-p python-mode-hook)))
                    (not (memq 'pipenv-mode (bound-and-true-p python-ts-mode-hook))))))
(princ (format "EGLOT_HOOKS=%S\n"
               (and (memq 'eglot-ensure (bound-and-true-p python-mode-hook))
                    (memq 'eglot-ensure (bound-and-true-p python-ts-mode-hook))
                    t)))
(require 'eglot)
(princ (format "EGLOT_RUFF=%S\n"
               (equal (cdr (assoc '(python-mode python-ts-mode) eglot-server-programs))
                      '("ruff" "server"))))
(let ((buf (find-file-noselect (getenv "TEST_PY"))))
  (with-current-buffer buf
    (princ (format "PY_BUF_MODE=%S\n" major-mode))
    (princ (format "PY_BUF_TABS=%S FILL=%S\n" indent-tabs-mode fill-column)))
  (kill-buffer buf))
EOF
if PY_OUT=$(TEST_PY="${SANDBOX_PY}" run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  PY_RC=0
else
  PY_RC=$?
fi

assert_exit_code 0 "${PY_RC}" "Python config & Eglot behavioral check exited cleanly"
assert_contains "PIPENV_PROJ_BOUND=t VAL=nil" "${PY_OUT}" "pipenv-with-projectile is explicitly nil"
assert_contains "PIPENV_DONT_LOAD_ENV=1" "${PY_OUT}" "PIPENV_DONT_LOAD_ENV is set to 1"
assert_contains "PY_HOOK_CLEAN=t" "${PY_OUT}" "pipenv-mode is not attached to python-mode or python-ts-mode hooks"
assert_contains "EGLOT_HOOKS=t" "${PY_OUT}" "eglot-ensure is registered on python-mode-hook and python-ts-mode-hook"
assert_contains "EGLOT_RUFF=t" "${PY_OUT}" "eglot-server-programs registers ruff server for python-mode and python-ts-mode"
assert_contains "PY_BUF_MODE=python-mode" "${PY_OUT}" "Opening .py file in sandbox enters python-mode cleanly offline"
assert_contains "PY_BUF_TABS=nil FILL=80" "${PY_OUT}" "Python buffer enforces spaces (indent-tabs-mode nil) and fill-column 80"

PY_CFG="${PROJECT_ROOT}/emacs/emacs.d.symlink/load.d/python-config.el"
assert_not_contains "pipenv-projectile-after-switch-extended" "$(cat "${PY_CFG}")" "pipenv-projectile-after-switch-extended absent from python-config.el"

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
              "~/.ENV"
              "~/.ssh/id_ed25519"
              (expand-file-name "secret.gpg" home)
              (expand-file-name "secret.age" home)
              (expand-file-name "cert.pem" home)
              (expand-file-name "CERT.PEM" home)
              (expand-file-name "private.key" home)
              (expand-file-name "bundle.p12" home)
              (expand-file-name "bundle.pfx" home)
              (expand-file-name "vault.kdbx" home)
              (expand-file-name ".netrc" home)
              (expand-file-name ".authinfo" home)
              (expand-file-name "AUTHINFO.gpg" home)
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
assert_file_mode "${SERVER_SOCK_PATH}" "700" "server-socket-dir has strict 0700 permissions"

CUSTOM_RUNTIME_DIR="${SANDBOX_HOME}/xdg_runtime"
mkdir -p "${CUSTOM_RUNTIME_DIR}"
chmod 700 "${CUSTOM_RUNTIME_DIR}"
cat <<'EOF' > "${EVAL_SCRIPT}"
(princ (format "RUNTIME_SOCK_DIR=%s\n" server-socket-dir))
EOF
if XDG_RT_OUT=$(env HOME="${SANDBOX_HOME}" XDG_STATE_HOME="${STATE_HOME}" XDG_RUNTIME_DIR="${CUSTOM_RUNTIME_DIR}" \
  emacs -Q --batch -l "${SANDBOX_HOME}/.emacs.d/early-init.el" -l "${SANDBOX_HOME}/.emacs" -l "${EVAL_SCRIPT}" 2>&1); then
  XDG_RT_RC=0
else
  XDG_RT_RC=$?
fi
rm -f "${EVAL_SCRIPT}"
assert_exit_code 0 "${XDG_RT_RC}" "Server socket check with XDG_RUNTIME_DIR set exited cleanly"
assert_contains "RUNTIME_SOCK_DIR=${CUSTOM_RUNTIME_DIR}/emacs" "${XDG_RT_OUT}" "server-socket-dir respects XDG_RUNTIME_DIR when set"

# ------------------------------------------------------------------------------
# 10. SEC-044 & early-init.el: Startup deferral, GC restoration, frame alist
# ------------------------------------------------------------------------------
info "10. SEC-044 & early-init.el: Standalone early-init tweaks, frame alist, GC & handler restoration"

EARLY_HOME="${SANDBOX_HOME}/early_only_home"
mkdir -p "${EARLY_HOME}"
ln -s "${PROJECT_ROOT}/emacs/emacs.d.symlink" "${EARLY_HOME}/.emacs.d"

cat <<'EOF' > "${EVAL_SCRIPT}"
(princ (format "PKG_AT_STARTUP=%S\n" package-enable-at-startup))
(princ (format "LOAD_PREFER_NEWER=%S\n" load-prefer-newer))
(princ (format "EARLY_GC_HIGH=%S\n" (and (= gc-cons-threshold most-positive-fixnum) (= gc-cons-percentage 0.6))))
(princ (format "EARLY_FRAME_UI=%S\n"
               (and (equal (cdr (assq 'menu-bar-lines default-frame-alist)) 0)
                    (equal (cdr (assq 'tool-bar-lines default-frame-alist)) 0)
                    (assq 'vertical-scroll-bars default-frame-alist)
                    (null (cdr (assq 'vertical-scroll-bars default-frame-alist))))))
(princ (format "EARLY_SPLASH_SUPPRESSED=%S\n"
               (and (eq inhibit-startup-screen t)
                    (eq inhibit-splash-screen t)
                    (equal initial-scratch-message "")
                    (equal inhibit-startup-echo-area-message user-login-name))))
(princ (format "EARLY_STATE_FALLBACK=%S\n"
               (string-prefix-p (expand-file-name "~/.local/state/emacs/")
                                (expand-file-name dotfiles-emacs-state-dir))))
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
      (let ((gc-restored (and (= gc-cons-threshold 800000) (= gc-cons-percentage 0.1))))
        (princ (format "BEFORE_HAS_EPA=%S\n" (not (null before-has-epa))))
        (princ (format "AFTER_INIT_NON_NIL=%S\n" after-non-nil))
        (princ (format "MERGED_CUSTOM=%S\n" has-custom))
        (princ (format "RESTORED_ALL_DEFAULTS=%S\n" has-defaults))
        (princ (format "GC_STILL_HIGH_BEFORE_STARTUP=%S\n" gc-still-high))
        (princ (format "GC_RESTORED_ON_STARTUP=%S\n" gc-restored))))))
EOF
if HANDLER_OUT=$(env -u XDG_RUNTIME_DIR \
  HOME="${EARLY_HOME}" \
  XDG_STATE_HOME="" \
  emacs -Q --batch \
    -l "${EARLY_HOME}/.emacs.d/early-init.el" \
    -l "${EVAL_SCRIPT}" 2>&1); then
  HANDLER_RC=0
else
  HANDLER_RC=$?
fi
rm -f "${EVAL_SCRIPT}"

assert_exit_code 0 "${HANDLER_RC}" "Standalone early-init.el lifecycle check exited cleanly"
assert_contains "PKG_AT_STARTUP=nil" "${HANDLER_OUT}" "early-init.el disables package-enable-at-startup"
assert_contains "LOAD_PREFER_NEWER=t" "${HANDLER_OUT}" "early-init.el sets load-prefer-newer to t"
assert_contains "EARLY_GC_HIGH=t" "${HANDLER_OUT}" "early-init.el raises gc-cons-threshold and gc-cons-percentage during init"
assert_contains "EARLY_FRAME_UI=t" "${HANDLER_OUT}" "early-init.el disables menu-bar-lines, tool-bar-lines, vertical-scroll-bars in default-frame-alist"
assert_contains "EARLY_SPLASH_SUPPRESSED=t" "${HANDLER_OUT}" "early-init.el inhibits startup splash screen and clears initial-scratch-message"
assert_contains "EARLY_STATE_FALLBACK=t" "${HANDLER_OUT}" "early-init.el falls back to ~/.local/state/emacs when XDG_STATE_HOME is empty"
assert_file_mode "${EARLY_HOME}/.local/state/emacs" "700" "early-init.el creates fallback ~/.local/state/emacs with mode 0700"
assert_contains "BEFORE_HAS_EPA=nil" "${HANDLER_OUT}" "file-name-handler-alist remains deferred during init"
assert_contains "AFTER_INIT_NON_NIL=t" "${HANDLER_OUT}" "file-name-handler-alist restored in after-init-hook (before emacs-startup-hook)"
assert_contains "MERGED_CUSTOM=t" "${HANDLER_OUT}" "file-name-handler-alist merge preserves custom handlers registered during init"
assert_contains "RESTORED_ALL_DEFAULTS=t" "${HANDLER_OUT}" "file-name-handler-alist restores all default handlers (including epa/tramp)"
assert_contains "GC_STILL_HIGH_BEFORE_STARTUP=t" "${HANDLER_OUT}" "GC threshold restoration remains deferred until emacs-startup-hook"
assert_contains "GC_RESTORED_ON_STARTUP=t" "${HANDLER_OUT}" "GC threshold (800000) and percentage (0.1) restored in emacs-startup-hook"

# ------------------------------------------------------------------------------
# 11. SEC-045 & security-config.el: EasyPG & dir-locals/file-local safety
# ------------------------------------------------------------------------------
info "11. SEC-045 & security-config.el: EasyPG hardening & dir-locals/file-local RCE blocking"

DIRLOCALS_PROJ="${SANDBOX_HOME}/dirlocals_proj"
mkdir -p "${DIRLOCALS_PROJ}"
DIRLOCAL_MARKER="${SANDBOX_HOME}/dirlocal_rce_marker"
FILELOCAL_MARKER="${SANDBOX_HOME}/filelocal_rce_marker"
cat <<EOF > "${DIRLOCALS_PROJ}/.dir-locals.el"
((nil . ((eval . (write-region "pwned" nil "${DIRLOCAL_MARKER}"))
         (load-path . ("/tmp/evil-dirlocal-load-path"))
         (compile-command . "echo evil-compile")
         (tab-width . 4))))
EOF
cat <<EOF > "${DIRLOCALS_PROJ}/target.txt"
-*- eval: (write-region "pwned" nil "${FILELOCAL_MARKER}"); -*-
hello
EOF

cat <<'EOF' > "${EVAL_SCRIPT}"
(princ (format "EPG_PINENTRY=%S\n" epg-pinentry-mode))
(princ (format "PW_EXPIRY_OK=%S VAL=%S\n"
               (and (integerp password-cache-expiry)
                    (> password-cache-expiry 0)
                    (<= password-cache-expiry 16))
               password-cache-expiry))
(princ (format "AUTH_SOURCES=%S\n" auth-sources))
(princ (format "AUTH_EXPIRY=%S\n" auth-source-cache-expiry))
(princ (format "EPA_INHIBIT_AUTOSAVE=%S\n" epa-file-inhibit-auto-save))
(princ (format "EPA_SELECT_KEYS=%S\n" epa-file-select-keys))
(princ (format "LOCAL_VARS_SAFE=%S\n" (and (eq enable-local-variables :safe)
                                             (null enable-local-eval)
                                             (eq vc-follow-symlinks 'ask)
                                             (memq 'load-path ignored-local-variables)
                                             (memq 'exec-path ignored-local-variables)
                                             (memq 'auto-mode-alist ignored-local-variables)
                                             (memq 'compile-command ignored-local-variables)
                                             t)))
(let ((orig-compile (bound-and-true-p compile-command))
      (buf (find-file-noselect (getenv "TEST_DIRLOCAL_FILE"))))
  (with-current-buffer buf
    (princ (format "DIRLOCAL_SAFE_TAB=%S\n" tab-width))
    (princ (format "DIRLOCAL_LOAD_PATH_CLEAN=%S\n" (not (member "/tmp/evil-dirlocal-load-path" load-path))))
    (princ (format "DIRLOCAL_COMPILE_CLEAN=%S\n" (equal (bound-and-true-p compile-command) orig-compile))))
  (kill-buffer buf))
EOF
if EPG_OUT=$(TEST_DIRLOCAL_FILE="${DIRLOCALS_PROJ}/target.txt" run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  EPG_RC=0
else
  EPG_RC=$?
fi

assert_exit_code 0 "${EPG_RC}" "EasyPG & dir-locals hardening check exited cleanly"
assert_contains "EPG_PINENTRY=ask" "${EPG_OUT}" "epg-pinentry-mode is 'ask (not 'loopback)"
assert_contains "PW_EXPIRY_OK=t" "${EPG_OUT}" "password-cache-expiry is <= 16 seconds"
assert_contains 'AUTH_SOURCES=("~/.authinfo.gpg")' "${EPG_OUT}" "auth-sources restricted to ~/.authinfo.gpg"
assert_contains "AUTH_EXPIRY=300" "${EPG_OUT}" "auth-source-cache-expiry is 300 seconds"
assert_contains "EPA_INHIBIT_AUTOSAVE=t" "${EPG_OUT}" "epa-file-inhibit-auto-save is t"
assert_contains "EPA_SELECT_KEYS=nil" "${EPG_OUT}" "epa-file-select-keys is nil"
assert_contains "LOCAL_VARS_SAFE=t" "${EPG_OUT}" "enable-local-variables=:safe, enable-local-eval=nil, dangerous local vars ignored"
assert_contains "DIRLOCAL_SAFE_TAB=4" "${EPG_OUT}" "Safe directory-local variable (tab-width 4) still applies"
assert_contains "DIRLOCAL_LOAD_PATH_CLEAN=t" "${EPG_OUT}" "Unsafe .dir-locals load-path override was ignored"
assert_contains "DIRLOCAL_COMPILE_CLEAN=t" "${EPG_OUT}" "Unsafe .dir-locals compile-command override was ignored"
assert_not_exists "${DIRLOCAL_MARKER}" "Unsafe .dir-locals.el eval payload was NOT executed"
assert_not_exists "${FILELOCAL_MARKER}" "Unsafe file-local eval payload was NOT executed"

# ------------------------------------------------------------------------------
# 12. ui-config.el: UI modes, indentation, treesit remap, windmove, window resize
# ------------------------------------------------------------------------------
info "12. ui-config.el: Behavioral UI, indentation, treesit remap, windmove & window resize"

cat <<'EOF' > "${EVAL_SCRIPT}"
(require 'cl-lib)
(require 'treesit)
(princ (format "DEFAULTS_INDENT=%S\n"
               (and (= (default-value 'tab-width) 2)
                    (null (default-value 'indent-tabs-mode))
                    (= (default-value 'fill-column) 80)
                    (eq (indirect-variable 'c-basic-offset) 'tab-width)
                    (eq (indirect-variable 'c-basic-indent) 'tab-width))))
(princ (format "UI_MODES=%S\n"
               (and (not (bound-and-true-p blink-cursor-mode))
                    (bound-and-true-p line-number-mode)
                    (bound-and-true-p column-number-mode)
                    (bound-and-true-p show-paren-mode)
                    (bound-and-true-p cua-mode)
                    (null cua-auto-tabify-rectangles)
                    (bound-and-true-p transient-mark-mode)
                    (bound-and-true-p global-font-lock-mode)
                    (not (bound-and-true-p menu-bar-mode))
                    (not (bound-and-true-p tool-bar-mode)))))
(princ (format "THEME_SAFE_MODUS=%S\n"
               (and (memq 'modus-vivendi custom-enabled-themes)
                    (not (memq 'monokai custom-enabled-themes))
                    t)))
(princ (format "FRAME_ALIST=%S\n"
               (and (equal (cdr (assq 'width default-frame-alist)) 90)
                    (equal (cdr (assq 'height default-frame-alist)) 70)
                    (equal (cdr (assq 'font default-frame-alist)) "IBM Plex Mono 14"))))
(princ (format "CLIPBOARD_XTERM=%S\n"
               (and (null mouse-drag-copy-region)
                    (null select-enable-primary)
                    (eq select-enable-clipboard t)
                    (eq select-active-regions t)
                    (eql xterm-query-timeout 1.0)
                    (equal xterm-extra-capabilities '(reportBackground modifyOtherKeys)))))
(princ (format "WINDMOVE_BINDS=%S\n"
               (and (eq (key-binding (kbd "C-x <up>")) 'windmove-up)
                    (eq (key-binding (kbd "C-x <down>")) 'windmove-down)
                    (eq (key-binding (kbd "C-x <right>")) 'windmove-right)
                    (eq (key-binding (kbd "C-x <left>")) 'windmove-left)
                    (eq (key-binding (kbd "C-c v")) 'halve-other-window-height))))

;; Behavioral: prog-mode vs text-mode vs shell-mode hooks
(with-temp-buffer
  (prog-mode)
  (princ (format "PROG_MODES=%S\n"
                 (and (bound-and-true-p display-line-numbers-mode)
                      (bound-and-true-p display-fill-column-indicator-mode)
                      t))))
(with-temp-buffer
  (text-mode)
  (princ (format "TEXT_MODES=%S\n"
                 (and (bound-and-true-p display-line-numbers-mode)
                      (not (bound-and-true-p display-fill-column-indicator-mode))))))
(princ (format "SHELL_ANSI=%S\n"
               (not (null (memq 'ansi-color-for-comint-mode-on shell-mode-hook)))))

;; Behavioral: halve-other-window-height actually resizes split windows
(delete-other-windows)
(split-window-below)
(let ((h-before (window-height))
      (other-before (window-height (next-window))))
  (halve-other-window-height)
  (let ((h-after (window-height))
        (other-after (window-height (next-window)))
        (expected-delta (/ other-before 2)))
    (princ (format "WIN_RESIZE_OK=%S\n"
                   (and (> expected-delta 0)
                        (= h-after (+ h-before expected-delta))
                        (= other-after (- other-before expected-delta)))))))

;; Behavioral: treesit remapping absent when grammars missing, populated when treesit-ready-p is t
(let ((no-grammar-ts (assq 'python-mode major-mode-remap-alist)))
  (princ (format "TS_UNAVAILABLE_EMPTY=%S\n" (null no-grammar-ts))))
(let ((major-mode-remap-alist nil))
  (cl-letf (((symbol-function 'treesit-ready-p) (lambda (_lang &optional _q) t)))
    (load (expand-file-name "load.d/ui-config" user-emacs-directory) nil t))
  (princ (format "TS_MOCKED_REMAP=%S\n"
                 (and (eq (cdr (assq 'python-mode major-mode-remap-alist)) 'python-ts-mode)
                      (eq (cdr (assq 'sh-mode major-mode-remap-alist)) 'bash-ts-mode)
                      (eq (cdr (assq 'bash-mode major-mode-remap-alist)) 'bash-ts-mode)
                      (eq (cdr (assq 'json-mode major-mode-remap-alist)) 'json-ts-mode)
                      (eq (cdr (assq 'yaml-mode major-mode-remap-alist)) 'yaml-ts-mode)
                      (eq (cdr (assq 'c-mode major-mode-remap-alist)) 'c-ts-mode)
                      (eq (cdr (assq 'toml-mode major-mode-remap-alist)) 'toml-ts-mode)))))
EOF
if UI_OUT=$(run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  UI_RC=0
else
  UI_RC=$?
fi

assert_exit_code 0 "${UI_RC}" "ui-config.el behavioral checks exited cleanly"
assert_contains "DEFAULTS_INDENT=t" "${UI_OUT}" "ui-config sets tab-width=2, indent-tabs-mode=nil, fill-column=80, c-basic-* aliases"
assert_contains "UI_MODES=t" "${UI_OUT}" "ui-config activates expected editing modes and disables menu/tool/blink bars"
assert_contains "THEME_SAFE_MODUS=t" "${UI_OUT}" "ui-config enables built-in modus-vivendi theme without monokai"
assert_contains "FRAME_ALIST=t" "${UI_OUT}" "ui-config adds width=90, height=70, font to default-frame-alist"
assert_contains "CLIPBOARD_XTERM=t" "${UI_OUT}" "ui-config configures clipboard and xterm query capabilities"
assert_contains "WINDMOVE_BINDS=t" "${UI_OUT}" "ui-config binds C-x <arrow> windmove keys and C-c v"
assert_contains "PROG_MODES=t" "${UI_OUT}" "prog-mode activates display-line-numbers-mode and fill-column indicator"
assert_contains "TEXT_MODES=t" "${UI_OUT}" "text-mode activates display-line-numbers-mode without fill-column indicator"
assert_contains "SHELL_ANSI=t" "${UI_OUT}" "shell-mode-hook registers ansi-color-for-comint-mode-on"
assert_contains "WIN_RESIZE_OK=t" "${UI_OUT}" "halve-other-window-height actually halves the other window on a split frame"
assert_contains "TS_UNAVAILABLE_EMPTY=t" "${UI_OUT}" "major-mode-remap-alist omits ts-mode remaps when grammars are unavailable"
assert_contains "TS_MOCKED_REMAP=t" "${UI_OUT}" "major-mode-remap-alist registers all 7 ts-mode remaps when treesit-ready-p is t"

# ------------------------------------------------------------------------------
# 13. behaviour-config.el: Trailing whitespace strip, backups, ido, auto-revert
# ------------------------------------------------------------------------------
info "13. behaviour-config.el: save-buffer whitespace strip, backup dir, ido-mode, auto-revert"

WS_FILE="${SANDBOX_HOME}/trailing_ws_probe.txt"
REV_FILE="${SANDBOX_HOME}/autorevert_probe.txt"
printf 'alpha   \nbeta\t \n\n' > "${WS_FILE}"
printf 'initial-v1\n' > "${REV_FILE}"

cat <<'EOF' > "${EVAL_SCRIPT}"
(run-hooks 'after-init-hook)
(run-hooks 'emacs-startup-hook)

(princ (format "BELL_AND_MISC=%S\n"
               (and (eq visible-bell t)
                    (eq ring-bell-function 'ignore)
                    (null (get 'downcase-region 'disabled))
                    (not (bound-and-true-p global-eldoc-mode))
                    (bound-and-true-p global-hl-line-mode))))
(princ (format "IDO_ACTIVE=%S\n"
               (and (bound-and-true-p ido-mode)
                    (eq ido-enable-flex-matching t)
                    (eq ido-everywhere t))))
(princ (format "AUTOREVERT_ACTIVE=%S\n"
               (and (bound-and-true-p global-auto-revert-mode)
                    (eq auto-revert-check-vc-info t))))
(princ (format "BACKUP_SETTINGS=%S\n"
               (and (equal backup-directory-alist '(("." . "~/.saves/")))
                    (eq backup-by-copying t)
                    (eq delete-old-versions t)
                    (= kept-new-versions 6)
                    (= kept-old-versions 2)
                    (eq version-control t))))

;; Behavioral: save-buffer triggers before-save-hook delete-trailing-whitespace and writes backup to ~/.saves/
(let ((ws-buf (find-file-noselect (getenv "TEST_WS_FILE"))))
  (with-current-buffer ws-buf
    (set-buffer-modified-p t)
    (save-buffer))
  (kill-buffer ws-buf))

;; Behavioral: auto-revert picks up external modification on disk without sleeping
(let ((rev-path (getenv "TEST_REV_FILE")))
  (let ((rev-buf (find-file-noselect rev-path)))
    (with-current-buffer rev-buf
      (let ((future-time (time-add (current-time) (seconds-to-time 10))))
        (with-temp-file rev-path
          (insert "updated-v2\n"))
        (set-file-times rev-path future-time)
        (auto-revert-buffers)
        (princ (format "REVERTED_OK=%S\n" (equal (buffer-string) "updated-v2\n")))))
    (kill-buffer rev-buf)))
EOF
if BEH_OUT=$(TEST_WS_FILE="${WS_FILE}" TEST_REV_FILE="${REV_FILE}" run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  BEH_RC=0
else
  BEH_RC=$?
fi

assert_exit_code 0 "${BEH_RC}" "behaviour-config.el checks exited cleanly"
assert_contains "BELL_AND_MISC=t" "${BEH_OUT}" "behaviour-config sets visible-bell, ignore ring-bell, downcase-region, hl-line, disables global-eldoc"
assert_contains "IDO_ACTIVE=t" "${BEH_OUT}" "ido-mode activates via after-init-hook with flex matching and ido-everywhere"
assert_contains "AUTOREVERT_ACTIVE=t" "${BEH_OUT}" "global-auto-revert-mode and auto-revert-check-vc-info are active"
assert_contains "BACKUP_SETTINGS=t" "${BEH_OUT}" "Centralized versioned backup policy configured"
assert_contains "REVERTED_OK=t" "${BEH_OUT}" "auto-revert-buffers reloads external on-disk modifications"

WS_SAVED="$(cat "${WS_FILE}")"
assert_eq $'alpha\nbeta' "${WS_SAVED}" "save-buffer strips trailing spaces, tabs, and trailing blank lines on disk"
assert_not_exists "${WS_FILE}~" "No sidecar tilde backup created next to edited file"
if compgen -G "${SANDBOX_HOME}/.saves/*trailing_ws_probe.txt*" >/dev/null; then
  pass "Versioned backup of saved file created inside ~/.saves/"
else
  fail "Centralized backup creation" "no backup found in ${SANDBOX_HOME}/.saves/"
fi

# ------------------------------------------------------------------------------
# 14. darwin-config.el: Non-Darwin guard + mocked system-type 'darwin behavior
# ------------------------------------------------------------------------------
info "14. darwin-config.el: Non-Darwin guard and simulated macOS behavior (mdfind, Hyper keys, exec-path)"

STUB_DARWIN_DIR="${SANDBOX_HOME}/stub_darwin_elisp"
mkdir -p "${STUB_DARWIN_DIR}"
cat <<'EOF' > "${STUB_DARWIN_DIR}/exec-path-from-shell.el"
(defvar exec-path-from-shell-arguments nil)
(defvar exec-path-from-shell-variables (list "PATH"))
(defvar dotfiles-test-exec-init-count 0)
(defun exec-path-from-shell-initialize ()
  (setq dotfiles-test-exec-init-count (1+ dotfiles-test-exec-init-count)))
(provide 'exec-path-from-shell)
EOF

# Non-Darwin guard check in clean emacs -Q --batch with system-type explicitly bound to 'gnu/linux
# (deterministic on both Linux and macOS hosts)
NON_DARWIN_SCRIPT="${SANDBOX_HOME}/eval_non_darwin.el"
cat <<'EOF' > "${NON_DARWIN_SCRIPT}"
(require 'locate)
(let ((system-type 'gnu/linux)
      (locate-command "locate"))
  (load (expand-file-name "load.d/darwin-config" (getenv "TEST_EMACS_DIR")) nil t)
  (princ (format "LINUX_NO_MDFIND=%S\n" (not (equal locate-command "mdfind"))))
  (princ (format "LINUX_NO_HYPER=%S\n" (null (key-binding [(hyper a)])))))
EOF
if NON_DARWIN_OUT=$(HOME="${SANDBOX_HOME}" TEST_EMACS_DIR="${SANDBOX_HOME}/.emacs.d" emacs -Q --batch -l "${NON_DARWIN_SCRIPT}" 2>&1); then
  NON_DARWIN_RC=0
else
  NON_DARWIN_RC=$?
fi

cat <<'EOF' > "${EVAL_SCRIPT}"
(require 'locate)

;; On simulated macOS in non-GUI mode: mdfind + Hyper keys active, exec-path-from-shell NOT initialized
(add-to-list 'load-path (getenv "STUB_DARWIN_DIR"))
(let ((system-type 'darwin)
      (window-system nil)
      (locate-command "locate"))
  (load (expand-file-name "load.d/darwin-config" user-emacs-directory) nil t)
  (princ (format "DARWIN_MDFIND=%S\n" (equal locate-command "mdfind")))
  (princ (format "DARWIN_HYPER_BINDS=%S\n"
                 (and (eq (lookup-key (current-global-map) [(hyper a)]) 'mark-whole-buffer)
                      (eq (lookup-key (current-global-map) [(hyper v)]) 'yank)
                      (eq (lookup-key (current-global-map) [(hyper c)]) 'kill-ring-save)
                      (eq (lookup-key (current-global-map) [(hyper s)]) 'save-buffer)
                      (eq (lookup-key (current-global-map) [(hyper l)]) 'goto-line)
                      (commandp (lookup-key (current-global-map) [(hyper w)]))
                      (eq (lookup-key (current-global-map) [(hyper z)]) 'undo))))
  (delete-other-windows)
  (split-window-below)
  (let ((w-before (length (window-list))))
    (call-interactively (key-binding [(hyper w)]))
    (princ (format "DARWIN_HYPER_W_DELETES=%S\n" (and (= w-before 2) (= (length (window-list)) 1)))))
  (princ (format "DARWIN_NOGUI_SKIP_EXEC=%S\n" (not (featurep 'exec-path-from-shell)))))

;; On simulated macOS GUI mode: exec-path-from-shell initializes with -l and LC_ALL
(let ((system-type 'darwin)
      (window-system 'ns)
      (locate-command "locate"))
  (load (expand-file-name "load.d/darwin-config" user-emacs-directory) nil t)
  (princ (format "DARWIN_GUI_EXEC=%S\n"
                 (and (equal exec-path-from-shell-arguments '("-l"))
                      (member "LC_ALL" exec-path-from-shell-variables)
                      (= dotfiles-test-exec-init-count 1)
                      t))))
EOF
if DARWIN_OUT=$(STUB_DARWIN_DIR="${STUB_DARWIN_DIR}" run_emacs_batch_file "${EVAL_SCRIPT}" 2>&1); then
  DARWIN_RC=0
else
  DARWIN_RC=$?
fi

assert_exit_code 0 "${NON_DARWIN_RC}" "darwin-config.el non-Darwin guard check exited cleanly"
assert_contains "LINUX_NO_MDFIND=t" "${NON_DARWIN_OUT}" "Non-Darwin host keeps default locate-command (not mdfind)"
assert_contains "LINUX_NO_HYPER=t" "${NON_DARWIN_OUT}" "Non-Darwin host does not bind Hyper shortcuts"
assert_exit_code 0 "${DARWIN_RC}" "darwin-config.el behavioral checks exited cleanly"
assert_contains "DARWIN_MDFIND=t" "${DARWIN_OUT}" "Darwin sets locate-command to mdfind"
assert_contains "DARWIN_HYPER_BINDS=t" "${DARWIN_OUT}" "Darwin binds all 7 Hyper shortcuts (H-a/v/c/s/l/w/z)"
assert_contains "DARWIN_HYPER_W_DELETES=t" "${DARWIN_OUT}" "Darwin H-w command deletes active window on a split frame"
assert_contains "DARWIN_NOGUI_SKIP_EXEC=t" "${DARWIN_OUT}" "Darwin terminal mode skips GUI exec-path-from-shell initialization"
assert_contains "DARWIN_GUI_EXEC=t" "${DARWIN_OUT}" "Darwin GUI mode initializes exec-path-from-shell with -l and LC_ALL"

# ------------------------------------------------------------------------------
# 15. Full offline startup smoke test in a freshly bootstrapped sandbox HOME
# ------------------------------------------------------------------------------
info "15. Full offline startup smoke test across early-init + .emacs + all modules"

FRESH_HOME="${SANDBOX_HOME}/fresh_boot_home"
make_sandbox_home "${FRESH_HOME}"
ln -s "${PROJECT_ROOT}/emacs/emacs.symlink" "${FRESH_HOME}/.emacs"
ln -s "${PROJECT_ROOT}/emacs/emacs.d.symlink" "${FRESH_HOME}/.emacs.d"

if FRESH_OUT=$(env -u XDG_RUNTIME_DIR \
  HOME="${FRESH_HOME}" \
  XDG_STATE_HOME="${FRESH_HOME}/.local/state" \
  emacs -Q --batch \
    -l "${FRESH_HOME}/.emacs.d/early-init.el" \
    -l "${FRESH_HOME}/.emacs" \
    --eval '(progn
              (run-hooks (quote after-init-hook))
              (run-hooks (quote emacs-startup-hook))
              (let ((expected-features (quote (early-init security-config 0package-config behaviour-config checker-config darwin-config latex-config python-config ui-config)))
                    (missing nil))
                (dolist (feat expected-features)
                  (unless (featurep feat)
                    (push feat missing)))
                (princ (format "ALL_FEATURES_LOADED=%S MISSING=%S\n" (null missing) missing)))
              (princ (format "UTF8_OK=%S\n" (eq buffer-file-coding-system (quote utf-8))))
              (princ (format "CROSS_MODULE_OK=%S\n"
                             (and (= gc-cons-threshold 800000)
                                  (= (default-value (quote tab-width)) 2)
                                  (memq (quote delete-trailing-whitespace) before-save-hook)
                                  (memq (quote modus-vivendi) custom-enabled-themes)
                                  (eq package-check-signature t)
                                  (not (null (bound-and-true-p ido-mode)))))))' 2>&1); then
  FRESH_RC=0
else
  FRESH_RC=$?
fi

assert_exit_code 0 "${FRESH_RC}" "Fresh sandbox offline Emacs boot exited 0"
assert_contains "ALL_FEATURES_LOADED=t" "${FRESH_OUT}" "All 9 expected Emacs configuration features loaded cleanly"
assert_contains "CROSS_MODULE_OK=t" "${FRESH_OUT}" "Cross-module runtime state (GC, indentation, hooks, theme, signature, ido) active"
assert_not_contains "Error (" "${FRESH_OUT}" "Fresh startup produced zero use-package/init errors"
assert_not_contains "Debugger entered" "${FRESH_OUT}" "Fresh startup entered zero Lisp debugger errors"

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
