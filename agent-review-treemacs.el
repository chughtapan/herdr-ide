;;; agent-review-treemacs.el --- Herdr nodes for Treemacs -*- lexical-binding: t; -*-

(require 'treemacs)
(require 'treemacs-treelib)

(defvar agent-review--roster)
(defvar agent-review--offline)
(declare-function agent-review--entries "agent-review")
(declare-function agent-review-attach "agent-review" (pane))
(declare-function agent-review-answer-request "agent-review" (pane))
(declare-function agent-review-start "agent-review" (dir kind name task))
(declare-function agent-review-console "agent-review" ())

(defvar agent-review-tree--use-cache nil)
(defvar-local agent-review-tree--rendered nil)

(defun agent-review-tree--width ()
  (let ((window (get-buffer-window (current-buffer) t)))
    (if window (window-body-width window) treemacs-width)))

(defun agent-review-tree--item (row)
  (let* ((fields (cadr row))
         (name (aref fields 0))
         (kind (aref fields 1))
         (state (aref fields 2))
         (width (max 4 (- (agent-review-tree--width) 7)))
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

(defun agent-review-tree--items ()
  (append
   (condition-case err
       (let ((rows (if agent-review-tree--use-cache agent-review--roster
                     (agent-review--entries))))
         (setq agent-review-tree--rendered (list (agent-review-tree--width) agent-review--offline rows))
         (if agent-review--offline
             '((offline "Herdr unavailable" "Waiting for the next Herdr snapshot"))
           (mapcar #'agent-review-tree--item rows)))
     (error (list (list 'offline "Herdr unavailable" (error-message-string err)))))
   (list (list 'new (propertize "Start agent…" 'face 'shadow))
         (list 'console (propertize "Open Herdr console" 'face 'shadow)))))

(defun agent-review-tree--refresh (rows)
  "Refresh visible, expanded Herdr rows when their contents or width change."
  (dolist (buffer (buffer-list))
    (when-let* ((window (get-buffer-window buffer t))
                ((eq (buffer-local-value 'major-mode buffer) 'treemacs-mode)))
      (with-selected-window window
        (when-let* ((node (treemacs-find-in-dom 'agent-review-herdr))
                    (pos (treemacs-dom-node->position node))
                    ((treemacs-is-node-expanded? pos))
                    ((not (equal agent-review-tree--rendered
                                 (list (agent-review-tree--width) agent-review--offline rows)))))
          (let ((agent-review-tree--use-cache t))
            (treemacs-update-node 'agent-review-herdr)))))))

(defun agent-review-tree--activate (&optional _arg)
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
          ('new (call-interactively #'agent-review-start))
          ('console (agent-review-console))
          (_ (unless (assoc id agent-review--roster) (user-error "This agent has left the roster"))
             (if (equal (aref (cadr (assoc id agent-review--roster)) 2) "blocked")
                 (agent-review-answer-request id)
               (agent-review-attach id))))))))

(defun agent-review-tree--click (event)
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
          ((or 'treemacs-agent-review-herdr-open 'treemacs-agent-review-herdr-closed)
           (treemacs-TAB-action))
          ('treemacs-agent-review-item-closed (agent-review-tree--activate)))))))

(defvar-keymap agent-review-tree--mouse-map
  "<down-mouse-1>" #'ignore
  "<mouse-1>" #'agent-review-tree--click
  "<double-mouse-1>" #'ignore)

(defun agent-review-tree--clickable (text)
  (propertize text 'keymap agent-review-tree--mouse-map 'mouse-face 'highlight))

(treemacs-define-leaf-node-type agent-review-item
  :icon (agent-review-tree--clickable (or (nth 3 item) "  "))
  :key (car item) :label (agent-review-tree--clickable (nth 1 item))
  :more-properties (list 'help-echo (nth 2 item))
  :ret-action #'agent-review-tree--activate
  :double-click-action #'agent-review-tree--activate)

(treemacs-define-entry-node-type agent-review-herdr
  :key 'agent-review-herdr :label (agent-review-tree--clickable (propertize "Herdr agents" 'face 'treemacs-root-face))
  :closed-icon (agent-review-tree--clickable treemacs-icon-root-closed)
  :open-icon (agent-review-tree--clickable treemacs-icon-root-open)
  :children (agent-review-tree--items)
  :child-type 'agent-review-item)

(treemacs-enable-top-level-extension :extension 'agent-review-herdr :position 'bottom)
;; Existing sidebars already rendered their roots before registration.
;; Insert just this extension; a sidebar still initializing will render it normally.
(dolist (buffer (buffer-list))
  (with-current-buffer buffer
    (when (and (eq major-mode 'treemacs-mode)
               (bound-and-true-p treemacs-dom)
               (markerp treemacs--projects-end)
               (marker-position treemacs--projects-end)
               (not (treemacs-find-in-dom 'agent-review-herdr)))
      (save-excursion
        (goto-char (point-max))
        (let ((end (marker-position treemacs--projects-end)))
          (treemacs-with-writable-buffer
           (unless (bobp) (treemacs--insert-root-separator))
           (treemacs--render-extension 'agent-review-herdr))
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
                             '(treemacs-agent-review-herdr-open treemacs-agent-review-herdr-closed
                               treemacs-agent-review-item-closed))))
            (treemacs-with-writable-buffer
             (with-silent-modifications
               (put-text-property (line-beginning-position) (line-end-position)
                                  'keymap agent-review-tree--mouse-map))))
          (forward-line 1))))))

(provide 'agent-review-treemacs)
;;; agent-review-treemacs.el ends here
