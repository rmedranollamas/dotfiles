;;; latex-config.el --- Configs for AuCTeX. -*- lexical-binding: t; -*-

(defvar TeX-auto-local)
(defvar TeX-style-local)
(defvar TeX-auto-save)
(defvar TeX-parse-self)
(defvar TeX-style-path)
(defvar TeX-command-list)
(defvar TeX-master)
(defvar TeX-PDF-mode)
(defvar ispell-extra-args)
(defvar TeX-source-correlate-method)
(defvar TeX-source-correlate-mode)
(defvar TeX-source-correlate-start-server)
(defvar TeX-view-program-selection)
(defvar auctex-latexmk-inherit-TeX-PDF-mode)
(declare-function auctex-latexmk-setup "auctex-latexmk")
(declare-function LaTeX-math-mode "latex")
(declare-function turn-on-flyspell "flyspell")

;; Basics: disable auto-loading of untrusted repo-local auto/*.el and style/*.el.
(use-package auctex
  :ensure nil
  :defer t
  :mode ("\\.tex\\'" . latex-mode)
  :hook ((LaTeX-mode . visual-line-mode)
         (LaTeX-mode . LaTeX-math-mode)
         (LaTeX-mode . turn-on-flyspell)
         (LaTeX-mode . TeX-source-correlate-mode))
  :init
  (setq TeX-auto-local nil
        TeX-style-local nil
        TeX-parse-self nil
        TeX-auto-save nil
        TeX-master nil
        TeX-PDF-mode t
        ispell-extra-args '("--sug-mode=fast")
        TeX-source-correlate-method 'synctex
        TeX-source-correlate-mode t
        TeX-source-correlate-start-server nil)
  (cond
   ((eq system-type 'darwin)
    ;; Use AUCTeX's maintained built-in displayline viewer entry (POSIX-safe quoting).
    (setq TeX-view-program-selection '((output-pdf "displayline"))))
   ((eq system-type 'gnu/linux)
    (setq TeX-view-program-selection
          `((output-pdf ,(cond ((fboundp 'pdf-tools-install) "PDF Tools")
                               ((executable-find "evince") "Evince")
                               (t "xdg-open")))))))
  :config
  ;; Ensure no relative style/auto directories remain in TeX-style-path.
  (when (boundp 'TeX-style-path)
    (let (filtered)
      (dolist (dir TeX-style-path)
        (when (and (stringp dir) (file-name-absolute-p dir))
          (push dir filtered)))
      (setq TeX-style-path (nreverse filtered)))))

;; Use latexmk only if installed, passing -norc so untrusted repo .latexmkrc Perl
;; files are never automatically executed.
(use-package auctex-latexmk
  :ensure nil
  :if (locate-library "auctex-latexmk")
  :after auctex
  :config
  (auctex-latexmk-setup)
  (setq auctex-latexmk-inherit-TeX-PDF-mode t)
  (when (boundp 'TeX-command-list)
    (let ((entry (assoc "LatexMk" TeX-command-list)))
      (when (and entry
                 (stringp (cadr entry))
                 (string-prefix-p "latexmk " (cadr entry))
                 (not (string-match-p "-norc" (cadr entry))))
        (setcar (cdr entry)
                (replace-regexp-in-string
                 "\\`latexmk " "latexmk -norc " (cadr entry)))))))

(provide 'latex-config)
;;; latex-config.el ends here
