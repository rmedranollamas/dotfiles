;;; checker-config.el --- Syntax checking. -*- lexical-binding: t; -*-

(defvar flycheck-disabled-checkers)
(declare-function flycheck-mode "flycheck" (&optional arg))
(declare-function trusted-content-p "files")

(defconst dotfiles-flycheck-disabled-checkers
  '(emacs-lisp
    emacs-lisp-checkdoc
    perl
    python-pylint
    python-mypy
    javascript-eslint)
  "Code-executing Flycheck checkers disabled by default.")

;; Flycheck config deferred on prog-mode, gated on Emacs 30+ `trusted-content-p'
;; and excluding Emacs Lisp modes to prevent zero-click RCE on untrusted files.
(use-package flycheck
  :ensure nil
  :defer t
  :init
  (setq flycheck-disabled-checkers
        (if (boundp 'flycheck-disabled-checkers)
            (delete-dups (append dotfiles-flycheck-disabled-checkers
                                 flycheck-disabled-checkers))
          (copy-sequence dotfiles-flycheck-disabled-checkers)))
  :hook (prog-mode . (lambda ()
                       (when (and (not (derived-mode-p 'lisp-interaction-mode 'emacs-lisp-mode))
                                  (fboundp 'trusted-content-p)
                                  (trusted-content-p)
                                  (locate-library "flycheck"))
                         (flycheck-mode 1))))
  :config
  (dolist (checker dotfiles-flycheck-disabled-checkers)
    (add-to-list 'flycheck-disabled-checkers checker))
  (use-package flycheck-color-mode-line
    :ensure nil
    :if (locate-library "flycheck-color-mode-line")
    :hook (flycheck-mode . flycheck-color-mode-line-mode))
  (use-package flycheck-pos-tip
    :ensure nil
    :if (locate-library "flycheck-pos-tip")
    :hook (flycheck-mode . flycheck-pos-tip-mode)))

(provide 'checker-config)
;;; checker-config.el ends here
