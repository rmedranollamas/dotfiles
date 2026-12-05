;;; python-config.el --- python-mode configuration. -*- lexical-binding: t; -*-

(defvar pipenv-with-projectile)
(defvar eglot-server-programs)

;; Opt-in pipenv support only: never auto-activate on python-mode or Projectile
;; switches, never load repo .env files, and never auto-spawn shells or REPLs.
(use-package pipenv
  :ensure nil
  :defer t
  :init
  (setq pipenv-with-projectile nil)
  (setenv "PIPENV_DONT_LOAD_ENV" "1"))

;; Modern Python LSP with Eglot (built-in in Emacs 29+).
(use-package eglot
  :ensure nil
  :defer t
  :hook ((python-mode . eglot-ensure)
         (python-ts-mode . eglot-ensure))
  :config
  (add-to-list 'eglot-server-programs
               '((python-mode python-ts-mode) . ("ruff" "server"))))

(provide 'python-config)
;;; python-config.el ends here
