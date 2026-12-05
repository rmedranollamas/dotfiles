;;; early-init.el --- Early initialization configuration. -*- lexical-binding: t; -*-

;; Private 0700 state directory outside the dotfiles repository for mutable Emacs state.
(defconst dotfiles-emacs-state-dir
  (file-name-as-directory
   (expand-file-name
    "emacs"
    (let ((xdg-state (getenv "XDG_STATE_HOME")))
      (if (and xdg-state (> (length xdg-state) 0))
          xdg-state
        (expand-file-name "~/.local/state")))))
  "Private 0700 directory outside the dotfiles repo for mutable Emacs state.")

(with-file-modes #o700
  (make-directory dotfiles-emacs-state-dir t))
(set-file-modes dotfiles-emacs-state-dir #o700)

;; Redirect native-compilation cache outside the dotfiles repository when native-comp is active.
(when (and (fboundp 'startup-redirect-eln-cache)
           (boundp 'native-comp-eln-load-path))
  (startup-redirect-eln-cache
   (expand-file-name "eln-cache" dotfiles-emacs-state-dir)))

;; Set high GC threshold during init.
(setq gc-cons-threshold most-positive-fixnum
      gc-cons-percentage 0.6)

;; Defer file-name-handler-alist during init.
(defvar default-file-name-handler-alist file-name-handler-alist)
(setq file-name-handler-alist nil)

;; Restore file-name-handler-alist in after-init-hook (before command-line-1
;; opens CLI file arguments such as .gpg files), merging any handlers added
;; during init rather than overwriting them.
(add-hook 'after-init-hook
          (lambda ()
            (setq file-name-handler-alist
                  (delete-dups
                   (append file-name-handler-alist
                           default-file-name-handler-alist))))
          -90)

;; Restore GC threshold after startup completes.
(add-hook 'emacs-startup-hook
          (lambda ()
            (setq gc-cons-threshold 800000 ; 800KB default
                  gc-cons-percentage 0.1)))

;; Prefer loading newer compiled files.
(setq load-prefer-newer t)

;; Disable package initialization before loading init file.
(setq package-enable-at-startup nil)

;; Disable UI frame clutter before frame is drawn to avoid redraw flashing.
(push '(menu-bar-lines . 0) default-frame-alist)
(push '(tool-bar-lines . 0) default-frame-alist)
(push '(vertical-scroll-bars . nil) default-frame-alist)

;; Inhibit startup messages and splash screens.
(setq inhibit-startup-screen t
      inhibit-startup-echo-area-message user-login-name
      inhibit-splash-screen t
      initial-scratch-message "")

;; Silence native compilation warnings/errors if available.
(when (boundp 'native-comp-async-report-warnings-errors)
  (setq native-comp-async-report-warnings-errors 'silent))

;; Silence missing lexical-binding cookie warnings for legacy / third-party packages in Emacs 30+.
(defvar warning-inhibit-types nil)
(defvar warning-suppress-log-types nil)
(defvar warning-suppress-types nil)
(add-to-list 'warning-inhibit-types '(files missing-lexbind-cookie))
(add-to-list 'warning-suppress-log-types '(files missing-lexbind-cookie))
(add-to-list 'warning-suppress-types '(files missing-lexbind-cookie))

(provide 'early-init)
;;; early-init.el ends here
