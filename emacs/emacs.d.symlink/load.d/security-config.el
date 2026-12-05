;;; security-config.el --- Security hardenings and safe defaults. -*- lexical-binding: t; -*-

(defvar dotfiles-emacs-state-dir
  (file-name-as-directory
   (expand-file-name
    "emacs"
    (let ((xdg-state (getenv "XDG_STATE_HOME")))
      (if (and xdg-state (> (length xdg-state) 0))
          xdg-state
        (expand-file-name "~/.local/state")))))
  "Private 0700 directory outside the dotfiles repo for mutable Emacs state.")

(defvar package-check-signature)
(defvar gnutls-verify-error)
(defvar tls-checktrust)
(defvar gnutls-min-prime-bits)
(defvar network-security-level)
(defvar vc-follow-symlinks)
(defvar ignored-local-variables)
(defvar nsm-settings-file)
(defvar tramp-persistency-file-name)
(defvar tramp-backup-directory-alist)
(defvar tramp-auto-save-directory)
(defvar url-configuration-directory)
(defvar ido-save-directory-list-file)
(defvar bookmark-default-file)
(defvar recentf-save-file)
(defvar save-place-file)
(defvar eshell-directory-name)
(defvar transient-history-file)
(defvar transient-levels-file)
(defvar transient-values-file)
(defvar server-use-tcp)
(defvar server-socket-dir)
(defvar auth-sources)
(defvar auth-source-cache-expiry)
(defvar password-cache-expiry)
(defvar epg-pinentry-mode)
(defvar epa-file-inhibit-auto-save)
(defvar epa-file-select-keys)

;; Package & Network Security (fail closed on unsigned or tampered packages).
(setq package-check-signature t
      gnutls-verify-error t
      tls-checktrust t
      gnutls-min-prime-bits 2048
      network-security-level 'high)

;; File & Directory Local Variables Safety.
(setq enable-local-variables :safe
      enable-local-eval nil
      vc-follow-symlinks 'ask
      ignored-local-variables '(load-path exec-path auto-mode-alist compile-command))

;; Backup & Auto-save Isolation (atomic 0700 creation; fail closed on errors).
(let ((backup-dir (expand-file-name "~/.saves/"))
      (autosave-dir (expand-file-name "auto-saves/" dotfiles-emacs-state-dir))
      (autosave-list-dir (expand-file-name "auto-save-list/" dotfiles-emacs-state-dir)))
  (dolist (dir (list dotfiles-emacs-state-dir backup-dir autosave-dir autosave-list-dir))
    (with-file-modes #o700
      (make-directory dir t))
    (set-file-modes dir #o700)))

;; Redirect mutable Emacs runtime state outside the dotfiles repository.
(setq auto-save-file-name-transforms
      `((".*" ,(expand-file-name "auto-saves/" dotfiles-emacs-state-dir) t))
      auto-save-list-file-prefix
      (expand-file-name "auto-save-list/.saves-" dotfiles-emacs-state-dir)
      nsm-settings-file
      (expand-file-name "network-security.data" dotfiles-emacs-state-dir)
      tramp-persistency-file-name
      (expand-file-name "tramp" dotfiles-emacs-state-dir)
      url-configuration-directory
      (expand-file-name "url/" dotfiles-emacs-state-dir)
      ido-save-directory-list-file
      (expand-file-name "ido.last" dotfiles-emacs-state-dir)
      bookmark-default-file
      (expand-file-name "bookmarks" dotfiles-emacs-state-dir)
      recentf-save-file
      (expand-file-name "recentf" dotfiles-emacs-state-dir)
      save-place-file
      (expand-file-name "places" dotfiles-emacs-state-dir)
      eshell-directory-name
      (expand-file-name "eshell/" dotfiles-emacs-state-dir)
      transient-history-file
      (expand-file-name "transient/history.el" dotfiles-emacs-state-dir)
      transient-levels-file
      (expand-file-name "transient/levels.el" dotfiles-emacs-state-dir)
      transient-values-file
      (expand-file-name "transient/values.el" dotfiles-emacs-state-dir))

;; Never persist local backups or auto-saves of TRAMP remote/sudo files.
(setq tramp-backup-directory-alist nil
      tramp-auto-save-directory nil)

(defconst dotfiles-sensitive-file-regexp
  (mapconcat
   #'identity
   '("\\.\\(?:gpg\\|age\\|pem\\|key\\|p12\\|pfx\\|kdbx\\)\\'"
     "/\\.env\\(?:\\.[^/]*\\)?\\'"
     "/\\.ssh/"
     "authinfo"
     "/\\.netrc\\'"
     "\\`/[a-zA-Z0-9_-]+:[^/]*:"
     "\\`/\\(?:private/\\)?tmp/"
     "\\`/dev/shm/")
   "\\|")
  "Regexp matching paths excluded from Emacs backups and auto-saves.")

(defun dotfiles-sensitive-file-p (name)
  "Return non-nil if NAME refers to a remote (TRAMP) or sensitive file."
  (when (stringp name)
    (let ((case-fold-search t))
      (or (file-remote-p name)
          (string-match-p dotfiles-sensitive-file-regexp name)
          (let ((expanded (expand-file-name name)))
            (string-match-p dotfiles-sensitive-file-regexp expanded))))))

(setq backup-enable-predicate
      (lambda (name)
        (and (normal-backup-enable-predicate name)
             (not (dotfiles-sensitive-file-p name)))))

(defun dotfiles-disable-auto-save-for-sensitive-file ()
  "Disable `auto-save-mode' when visiting a sensitive or remote file."
  (when (and buffer-file-name
             (dotfiles-sensitive-file-p buffer-file-name))
    (auto-save-mode -1)))

(add-hook 'find-file-hook #'dotfiles-disable-auto-save-for-sensitive-file)

;; Server & Socket Isolation: never leave sockets in /tmp/emacs<uid>.
(require 'server)
(setq server-use-tcp nil)
(let ((xdg-runtime (getenv "XDG_RUNTIME_DIR")))
  (unless (and xdg-runtime (> (length xdg-runtime) 0))
    (setq server-socket-dir
          (expand-file-name "server" dotfiles-emacs-state-dir))
    (with-file-modes #o700
      (make-directory server-socket-dir t))
    (set-file-modes server-socket-dir #o700)))

;; Auth-Sources & EasyPG Hardening (external pinentry, minimal cache TTL).
(setq auth-sources '("~/.authinfo.gpg")
      auth-source-cache-expiry 300
      password-cache-expiry 16
      epg-pinentry-mode 'ask
      epa-file-inhibit-auto-save t
      epa-file-select-keys nil)

(provide 'security-config)
;;; security-config.el ends here
