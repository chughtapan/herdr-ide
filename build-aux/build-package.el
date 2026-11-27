;;; build-package.el --- Build the local package archive -*- lexical-binding: t; -*-

(require 'package)
(require 'tar-mode)

(let* ((root (expand-file-name "../" (file-name-directory load-file-name)))
       (descriptor (with-temp-buffer
                     (insert-file-contents (expand-file-name "agent-review.el" root))
                     (package-buffer-info)))
       (name (package-desc-full-name descriptor))
       (dist (expand-file-name "dist" root))
       (staging (make-temp-file "agent-review-build-" t))
       (pkg (expand-file-name name staging))
       (archive (expand-file-name (concat name ".tar") staging))
       (vendor (expand-file-name "lisp" root)))
  (unwind-protect
      (progn
        (make-directory pkg)
        (copy-directory (expand-file-name "docs" root) (expand-file-name "docs" pkg))
        (dolist (file '("README.md" "agent-review.el" "agent-review-side.el"
                        "agent-review-thread.el" "agent-review-links.el" "agent-review-treemacs.el"))
          (copy-file (expand-file-name file root) (expand-file-name file pkg)))
        (dolist (file (directory-files vendor t "\\`claude-code-ide.*\\.el\\'"))
          (copy-file file (expand-file-name (file-name-nondirectory file) pkg)))
        (copy-file (expand-file-name "LICENSE" vendor) (expand-file-name "LICENSE.upstream" pkg))
        (package-generate-description-file descriptor (expand-file-name "agent-review-pkg.el" pkg))
        (let ((default-directory staging)
              (process-environment (cons "COPYFILE_DISABLE=1" process-environment)))
          (unless (zerop (call-process "tar" nil t nil "-cf" archive name))
            (error "Could not build %s" archive)))
        (make-directory dist t)
        (copy-file archive (expand-file-name (file-name-nondirectory archive) dist) t)
        (message "Built %s/%s.tar" dist name))
    (delete-directory staging t)))
