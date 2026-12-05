;;; 0package-config.el --- Package manager and core packages config. -*- lexical-binding: t; -*-

(defvar dotfiles-emacs-state-dir
  (file-name-as-directory
   (expand-file-name
    "emacs"
    (let ((xdg-state (getenv "XDG_STATE_HOME")))
      (if (and xdg-state (> (length xdg-state) 0))
          xdg-state
        (expand-file-name "~/.local/state")))))
  "Private 0700 directory outside the dotfiles repo for mutable Emacs state.")

(defvar projectile-cache-file)
(defvar projectile-known-projects-file)
(defvar projectile-enable-caching)
(defvar projectile-mode-map)
(declare-function projectile-mode "projectile" (&optional arg))

(require 'package)

;; Redirect ELPA packages and GnuPG keyring outside the dotfiles repository.
(setq package-user-dir (expand-file-name "elpa" dotfiles-emacs-state-dir)
      package-gnupghome-dir (expand-file-name "gnupg" package-user-dir))

;; Signed GNU and NonGNU ELPA prioritized over MELPA Stable.
(setq package-archives
      '(("gnu"          . "https://elpa.gnu.org/packages/")
        ("nongnu"       . "https://elpa.nongnu.org/nongnu/")
        ("melpa-stable" . "https://stable.melpa.org/packages/")))

(setq package-archive-priorities
      '(("gnu"          . 30)
        ("nongnu"       . 20)
        ("melpa-stable" . 10)))

(setq package-pinned-packages
      '((auctex                   . "gnu")
        (projectile               . "nongnu")
        (flycheck                 . "nongnu")
        (exec-path-from-shell     . "nongnu")
        (monokai-theme            . "nongnu")
        (rainbow-delimiters       . "nongnu")
        (flycheck-color-mode-line . "melpa-stable")
        (flycheck-pos-tip         . "melpa-stable")))

;; Silence missing lexical-binding cookie warnings for legacy / third-party autoloads.
(defvar warning-inhibit-types nil)
(defvar warning-suppress-log-types nil)
(defvar warning-suppress-types nil)
(add-to-list 'warning-inhibit-types '(files missing-lexbind-cookie))
(add-to-list 'warning-suppress-log-types '(files missing-lexbind-cookie))
(add-to-list 'warning-suppress-types '(files missing-lexbind-cookie))

(package-initialize)

;; In Emacs 29+, use-package is built into core.
;; Disable silent automatic package installation at startup.
(require 'use-package)
(setq use-package-always-ensure nil)

(defconst dotfiles-managed-packages
  '(auctex
    projectile
    flycheck
    exec-path-from-shell
    monokai-theme
    rainbow-delimiters)
  "Signed GNU/NonGNU ELPA packages installed by `dotfiles-install-packages'.")

(defun dotfiles-install-packages ()
  "Interactively refresh package archives and install signed dotfiles packages.
Respects `package-check-signature' and fails closed on verification errors."
  (interactive)
  (package-refresh-contents)
  (dolist (pkg dotfiles-managed-packages)
    (unless (package-installed-p pkg)
      (package-install pkg))))

(defun dotfiles-maybe-enable-projectile ()
  "Enable `projectile-mode' only when Projectile is already installed."
  (when (locate-library "projectile")
    (projectile-mode 1)))

;; Project management (loads only if installed; state files kept outside repo).
(use-package projectile
  :ensure nil
  :defer t
  :init
  (setq projectile-cache-file
        (expand-file-name "projectile.cache" dotfiles-emacs-state-dir)
        projectile-known-projects-file
        (expand-file-name "projectile-bookmarks.eld" dotfiles-emacs-state-dir))
  (add-hook 'after-init-hook #'dotfiles-maybe-enable-projectile)
  :bind (:map projectile-mode-map
              ("C-c p" . projectile-command-map))
  :config
  (setq projectile-enable-caching t))

(provide '0package-config)
;;; 0package-config.el ends here
