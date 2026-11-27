;;; agent-review-side.el --- Route review questions to background chats -*- lexical-binding: t; -*-

(defcustom agent-review-questions-in-side-chats t
  "Send Ask questions to separate Herdr panes. Proposals use the selected agent."
  :type 'boolean :group 'applications)

(defvar agent-review-side--selected (make-hash-table :test #'equal)
  "Parent pane ID to selected side pane ID, or (new . TITLE).")
(defvar agent-review-side--starting (make-hash-table :test #'equal)
  "Parent pane ID to side pane ID while its agent starts.")

(defun agent-review-side--label (row)
  (let ((fields (cadr row)))
    (when (> (length fields) 6) (aref fields 6))))

(defun agent-review-side--parent (row)
  (let ((label (agent-review-side--label row)))
    (when (and label (string-match "\\`Review | \\([^|]+\\) | " label))
      (match-string 1 label))))

(defun agent-review-side--children (parent rows)
  (seq-filter (lambda (row) (equal parent (agent-review-side--parent row))) rows))

(defun agent-review-side--fork-args (kind ref)
  (let* ((value (alist-get 'value ref))
         (uuid "[[:xdigit:]]\\{8\\}-[[:xdigit:]]\\{4\\}-[[:xdigit:]]\\{4\\}-[[:xdigit:]]\\{4\\}-[[:xdigit:]]\\{12\\}")
         (id (and (stringp value)
                  (pcase (alist-get 'kind ref)
                    ("id" value)
                    ("path" (when (string-match (concat "\\(" uuid "\\)\\.jsonl\\'") value)
                              (match-string 1 value)))))))
    (when (and id (or (null (alist-get 'agent ref)) (equal kind (alist-get 'agent ref))))
      (cond
       ((and (member kind '("codex" "claude")) (string-match-p (concat "\\`" uuid "\\'") id))
        (if (equal kind "codex") (list "fork" id) (list "--resume" id "--fork-session")))
       ((and (equal kind "opencode") (string-match-p "\\`ses_[[:alnum:]_-]+\\'" id))
        (list "--session" id "--fork"))))))

(defun agent-review-side--choices (children)
  (mapcar (lambda (child)
            (cons (format "%s [%s]" (agent-review-side--label child) (car child))
                  (car child))) children))

(defun agent-review-side-chats ()
  "Choose a live review side chat for subsequent Ask questions, or name a new one."
  (interactive)
  (let* ((row (agent-review--review-recipient (agent-review--root) nil))
         (parent (car row))
         (children (agent-review-side--children parent (agent-review--entries)))
         (choices (agent-review-side--choices children))
         (choice (completing-read (format "Side chat for %s: " (aref (cadr row) 0))
                                  (cons "New side chat…" (mapcar #'car choices)) nil t))
         (target (cdr (assoc choice choices))))
    (if target
        (puthash parent target agent-review-side--selected)
      (let ((title (string-trim (read-string "New chat topic: "))))
        (when (string-empty-p title) (user-error "Enter a topic"))
        (puthash parent (cons 'new title) agent-review-side--selected)))
    (message "The next Ask for %s will use %s" (aref (cadr row) 0) choice)))

(defun agent-review-side--finish-start (parent pane label thread prompt proc _event)
  "Deliver PROMPT once the side agent in PANE is ready, or record its failure."
  (when (memq (process-status proc) '(exit signal))
    (remhash parent agent-review-side--starting)
    (let ((log (process-buffer proc)))
      (unwind-protect
          (condition-case err
              (progn
                (unless (and (eq (process-status proc) 'exit)
                             (zerop (process-exit-status proc)))
                  (error "Herdr startup failed: %s"
                         (with-current-buffer log (string-trim (buffer-string)))))
                (puthash parent pane agent-review-side--selected)
                (agent-review--prompt pane prompt))
            (error
             (setf (agent-review-thread-problem thread)
                   (format "Side chat %s: %s" label (error-message-string err))
                   (agent-review-thread-send-failed thread) t)
             (message "%s" (agent-review-thread-problem thread))))
        (kill-buffer log)))))

(defun agent-review-side--start (row thread prompt title)
  (let* ((parent (car row))
         (agent (alist-get 'agent (agent-review--result "agent" "get" parent)))
         (kind (alist-get 'agent agent))
         (workspace (alist-get 'workspace_id agent))
         (dir (agent-review--row-directory row))
         (args (agent-review-side--fork-args kind (alist-get 'agent_session agent))))
    (unless (and (equal parent (alist-get 'pane_id agent)) workspace dir (stringp kind))
      (user-error "Herdr could not identify the parent agent, workspace and directory"))
    (let* ((label (format "Review | %s | %s (%s)" parent
                          (truncate-string-to-width (replace-regexp-in-string "[[:cntrl:]]" " " title) 60)
                          (if args "fork" "fresh")))
           (tab (agent-review--result "tab" "create" "--workspace" workspace "--no-focus"
                                      "--label" label "--cwd" dir))
           (pane (alist-get 'pane_id (alist-get 'root_pane tab)))
           (name (concat "review-" (substring (secure-hash 'sha1 (format "%s-%s" pane (float-time))) 0 12))))
      (unless (and (stringp pane) (not (equal pane parent)))
        (user-error "Herdr returned no distinct side pane for %s" label))
      (let ((log (generate-new-buffer " *Herdr side chat startup*")))
        (puthash parent pane agent-review-side--starting)
        (condition-case err
            (make-process
             :name name :buffer log :noquery t :connection-type 'pipe
             :command (agent-review--start-command name kind pane args)
             :sentinel
             (apply-partially #'agent-review-side--finish-start parent pane label thread prompt))
          (error (remhash parent agent-review-side--starting) (kill-buffer log)
                 (signal (car err) (cdr err)))))
      pane)))

(defun agent-review-side--send (row thread prompt)
  "Send PROMPT to the chosen side chat for ROW, creating one if needed."
  (let* ((parent (car row))
         (choice (gethash parent agent-review-side--selected)))
    (when (gethash parent agent-review-side--starting)
      (user-error "The side chat for %s is starting. Try again once it is ready" parent))
    (let* ((children (agent-review-side--children parent (agent-review--entries)))
           (pane (cond
                  ((consp choice) nil) ; Explicit request for a new topic.
                  ((stringp choice)
                   (or (car (assoc choice children))
                       (user-error "Selected side chat has closed. Use M-x agent-review-side-chats to choose again")))
                  ((cdr children)
                   (let ((options (agent-review-side--choices children)))
                     (cdr (assoc (completing-read "Continue side chat: " options nil t) options))))
                  (t (caar children)))))
      (if pane
          (progn
            (agent-review--prompt pane prompt)
            (puthash parent pane agent-review-side--selected)
            pane)
        (agent-review-side--start row thread prompt
                                 (if (consp choice) (cdr choice)
                                   (agent-review-thread-question thread)))))))

(provide 'agent-review-side)
