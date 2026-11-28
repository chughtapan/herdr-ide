;;; herdr-ide-treemacs.el --- Herdr nodes for Treemacs -*- lexical-binding: t; -*-

(require 'treemacs)
(require 'treemacs-treelib)

(defvar herdr-ide--roster)
(defvar herdr-ide--offline)
(declare-function herdr-ide--entries "herdr-ide")
(declare-function herdr-ide-attach "herdr-ide" (pane))
(declare-function herdr-ide-answer-request "herdr-ide" (pane &optional background))
(declare-function herdr-ide-start "herdr-ide" (dir kind &optional name task))
(declare-function herdr-ide-console "herdr-ide" ())

(defvar herdr-ide-tree--use-cache nil)
(defvar-local herdr-ide-tree--rendered nil)

(defun herdr-ide-tree--width ()
  (let ((window (get-buffer-window (current-buffer) t)))
    (if window (window-body-width window) treemacs-width)))

(defun herdr-ide-tree--item (row)
  (let* ((fields (cadr row))
         (name (aref fields 0))
         (kind (aref fields 1))
         (state (aref fields 2))
         (width (max 4 (- (herdr-ide-tree--width) 7)))
         (context (string-join (seq-remove #'string-empty-p
                                           (list (aref fields 5) (aref fields 6))) " · "))
         (color (pcase state ("blocked" 'warning) ("working" 'font-lock-keyword-face)
                       ("done" 'success) (_ 'shadow)))
         (detail (if (or (string-empty-p kind) (equal name kind)) name
                   (concat name " · " kind)))
         ;; Display two screen lines as one Treemacs button.  Navigation and
         ;; expansion still operate on one logical line and one pane identity.
         (line (truncate-string-to-width detail width nil nil "…"))
         (prefix (unless (string-empty-p context)
                   (concat (truncate-string-to-width context width nil nil "…")
                           "\n    "))))
    (list (car row)
          (concat (when prefix (propertize " " 'display prefix 'face 'shadow))
                  (propertize line 'face 'treemacs-file-face))
          (string-join (append fields nil) "  ")
          (propertize "● " 'face color))))

(defun herdr-ide-tree--items ()
  (append
   (condition-case err
       (let ((rows (if herdr-ide-tree--use-cache herdr-ide--roster
                     (herdr-ide--entries))))
         (setq herdr-ide-tree--rendered (list (herdr-ide-tree--width) herdr-ide--offline rows))
         (if herdr-ide--offline
             '((offline "Herdr unavailable" "Waiting for the next Herdr snapshot"))
           (mapcar #'herdr-ide-tree--item rows)))
     (error (list (list 'offline "Herdr unavailable" (error-message-string err)))))
   (list (list 'new (propertize "Start agent" 'face 'shadow))
         (list 'console (propertize "Open Herdr console" 'face 'shadow)))))

(defun herdr-ide-tree--refresh (rows)
  "Refresh visible, expanded Herdr rows when their contents or width change."
  (dolist (buffer (buffer-list))
    (when-let* ((window (get-buffer-window buffer t))
                ((eq (buffer-local-value 'major-mode buffer) 'treemacs-mode)))
      (with-selected-window window
        (when-let* ((node (treemacs-find-in-dom 'herdr-ide-herdr))
                    (pos (treemacs-dom-node->position node))
                    ((treemacs-is-node-expanded? pos))
                    ((not (equal herdr-ide-tree--rendered
                                 (list (herdr-ide-tree--width) herdr-ide--offline rows)))))
          (let ((herdr-ide-tree--use-cache t))
            (treemacs-update-node 'herdr-ide-herdr)))))))

(defun herdr-ide-tree--activate (&optional _arg)
  (let* ((btn (treemacs-current-button))
         (id (treemacs-button-get btn :key))
         (info (treemacs-button-get btn 'help-echo)))
    (if (eq id 'offline)
        (message "%s" info)
      (let ((window (get-mru-window nil nil t)))
        (unless (and window (not (window-dedicated-p window)))
          (user-error "Open an editing window in this frame"))
        (select-window window)
        (pcase id
          ('new (call-interactively #'herdr-ide-start))
          ('console (herdr-ide-console))
          (_ (let ((row (assoc id herdr-ide--roster)))
               (unless row (user-error "This agent has left the roster"))
               (if (equal (aref (cadr row) 2) "blocked")
                   (herdr-ide-answer-request id)
                 (herdr-ide-attach id)))))))))

(defun herdr-ide-tree--click (event)
  "Activate the Herdr row at EVENT, including clicks on its icon."
  (interactive "e")
  (let* ((pos (event-end event))
         (window (posn-window pos))
         (point (posn-point pos)))
    (when (and (window-live-p window) (integer-or-marker-p point))
      (select-window window)
      (goto-char point)
      (when-let* ((btn (treemacs-current-button)))
        (goto-char btn)
        (pcase (treemacs-button-get btn :state)
          ((or 'treemacs-herdr-ide-herdr-open 'treemacs-herdr-ide-herdr-closed)
           (treemacs-TAB-action))
          ('treemacs-herdr-ide-item-closed (herdr-ide-tree--activate)))))))

(defvar-keymap herdr-ide-tree--mouse-map
  "<down-mouse-1>" #'ignore
  "<mouse-1>" #'herdr-ide-tree--click
  "<double-mouse-1>" #'ignore)

(defun herdr-ide-tree--clickable (text)
  (propertize text 'keymap herdr-ide-tree--mouse-map 'mouse-face 'highlight))

(treemacs-define-leaf-node-type herdr-ide-item
  :icon (herdr-ide-tree--clickable (or (nth 3 item) "  "))
  :key (car item) :label (herdr-ide-tree--clickable (nth 1 item))
  :more-properties (list 'help-echo (nth 2 item))
  :ret-action #'herdr-ide-tree--activate
  :double-click-action #'herdr-ide-tree--activate)

(treemacs-define-entry-node-type herdr-ide-herdr
  :key 'herdr-ide-herdr :label (herdr-ide-tree--clickable (propertize "Herdr agents" 'face 'treemacs-root-face))
  :closed-icon (herdr-ide-tree--clickable treemacs-icon-root-closed)
  :open-icon (herdr-ide-tree--clickable treemacs-icon-root-open)
  :children (herdr-ide-tree--items)
  :child-type 'herdr-ide-item)

(treemacs-enable-top-level-extension :extension 'herdr-ide-herdr :position 'bottom)
;; Existing sidebars already rendered their roots before registration.
;; Insert just this extension; a sidebar still initializing will render it normally.
(dolist (buffer (buffer-list))
  (with-current-buffer buffer
    (when (and (eq major-mode 'treemacs-mode)
               (bound-and-true-p treemacs-dom)
               (markerp treemacs--projects-end)
               (marker-position treemacs--projects-end)
               (not (treemacs-find-in-dom 'herdr-ide-herdr)))
      (save-excursion
        (goto-char (point-max))
        (let ((end (marker-position treemacs--projects-end)))
          (treemacs-with-writable-buffer
           (unless (bobp) (treemacs--insert-root-separator))
           (treemacs--render-extension 'herdr-ide-herdr))
          (set-marker treemacs--projects-end end))))))

(dolist (buffer (buffer-list))
  (with-current-buffer buffer
    (when (and (eq major-mode 'treemacs-mode) (bound-and-true-p treemacs-dom))
      ;; Upgrade buttons already on screen when the user reloads the package.
      (save-excursion
        (goto-char (point-min))
        (while (< (point) (point-max))
          (when-let* ((btn (treemacs-current-button))
                      ((memq (treemacs-button-get btn :state)
                             '(treemacs-herdr-ide-herdr-open treemacs-herdr-ide-herdr-closed
                               treemacs-herdr-ide-item-closed))))
            (treemacs-with-writable-buffer
             (with-silent-modifications
               (put-text-property (line-beginning-position) (line-end-position)
                                  'keymap herdr-ide-tree--mouse-map))))
          (forward-line 1))))))

(provide 'herdr-ide-treemacs)
;;; herdr-ide-treemacs.el ends here
