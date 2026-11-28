;;; herdr-ide-side.el --- Route review questions to background chats -*- lexical-binding: t; -*-

(defcustom herdr-ide-questions-in-side-chats t
  "Send Ask questions to separate Herdr panes. Proposals use the selected agent."
  :type 'boolean :group 'applications)

(defvar herdr-ide-side--selected (make-hash-table :test #'equal)
  "Parent pane ID to selected side pane ID, or (new . TITLE).")
(defvar herdr-ide-side--starting (make-hash-table :test #'equal)
  "Parent pane ID to side pane ID while its agent starts.")

(defun herdr-ide-side--label (row)
  (let ((fields (cadr row)))
    (when (> (length fields) 6) (aref fields 6))))

(defun herdr-ide-side--parent (row)
  (let ((label (herdr-ide-side--label row)))
    (when (and label (string-match "\\`Review | \\([^|]+\\) | " label))
      (match-string 1 label))))

(defun herdr-ide-side--children (parent rows)
  (seq-filter (lambda (row) (equal parent (herdr-ide-side--parent row))) rows))

(defun herdr-ide-side--fork-args (kind ref)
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

(defun herdr-ide-side--choices (children)
  (mapcar (lambda (child)
            (cons (format "%s [%s]" (herdr-ide-side--label child) (car child))
                  (car child))) children))

(defun herdr-ide-side-chats ()
  "Choose a live review side chat for subsequent Ask questions, or name a new one."
  (interactive)
  (let* ((row (herdr-ide--review-recipient (herdr-ide--root) nil))
         (parent (car row))
         (children (herdr-ide-side--children parent (herdr-ide--entries)))
         (choices (herdr-ide-side--choices children))
         (choice (completing-read (format "Side chat for %s: " (aref (cadr row) 0))
                                  (cons "New side chat…" (mapcar #'car choices)) nil t))
         (target (cdr (assoc choice choices))))
    (if target
        (puthash parent target herdr-ide-side--selected)
      (let ((title (string-trim (read-string "New chat topic: "))))
        (when (string-empty-p title) (user-error "Enter a topic"))
        (puthash parent (cons 'new title) herdr-ide-side--selected)))
    (message "The next Ask for %s will use %s" (aref (cadr row) 0) choice)))

(defun herdr-ide-side--finish-start (parent pane label thread prompt proc _event)
  "Deliver PROMPT once the side agent in PANE is ready, or record its failure."
  (when (memq (process-status proc) '(exit signal))
    (remhash parent herdr-ide-side--starting)
    (let ((log (process-buffer proc)))
      (unwind-protect
          (condition-case err
              (progn
                (unless (and (eq (process-status proc) 'exit)
                             (zerop (process-exit-status proc)))
                  (error "Herdr startup failed: %s"
                         (with-current-buffer log (string-trim (buffer-string)))))
                (puthash parent pane herdr-ide-side--selected)
                (herdr-ide--prompt pane prompt))
            (error
             (setf (herdr-ide-thread-problem thread)
                   (format "Side chat %s: %s" label (error-message-string err))
                   (herdr-ide-thread-send-failed thread) t)
             (message "%s" (herdr-ide-thread-problem thread))))
        (kill-buffer log)))))

(defun herdr-ide-side--start (row thread prompt title)
  (let* ((parent (car row))
         (agent (alist-get 'agent (herdr-ide--result "agent" "get" parent)))
         (kind (alist-get 'agent agent))
         (workspace (alist-get 'workspace_id agent))
         (dir (herdr-ide--row-directory row))
         (args (herdr-ide-side--fork-args kind (alist-get 'agent_session agent))))
    (unless (and (equal parent (alist-get 'pane_id agent)) workspace dir (stringp kind))
      (user-error "Herdr could not identify the parent agent, workspace and directory"))
    (let* ((label (format "Review | %s | %s (%s)" parent
                          (truncate-string-to-width (replace-regexp-in-string "[[:cntrl:]]" " " title) 60)
                          (if args "fork" "fresh")))
           (tab (herdr-ide--result "tab" "create" "--workspace" workspace "--no-focus"
                                      "--label" label "--cwd" dir))
           (pane (alist-get 'pane_id (alist-get 'root_pane tab)))
           (name (concat "review-" (substring (secure-hash 'sha1 (format "%s-%s" pane (float-time))) 0 12))))
      (unless (and (stringp pane) (not (equal pane parent)))
        (user-error "Herdr returned no distinct side pane for %s" label))
      (let ((log (generate-new-buffer " *Herdr side chat startup*")))
        (puthash parent pane herdr-ide-side--starting)
        (condition-case err
            (make-process
             :name name :buffer log :noquery t :connection-type 'pipe
             :command (herdr-ide--start-command name kind pane args)
             :sentinel
             (apply-partially #'herdr-ide-side--finish-start parent pane label thread prompt))
          (error (remhash parent herdr-ide-side--starting) (kill-buffer log)
                 (signal (car err) (cdr err)))))
      pane)))

(defun herdr-ide-side--send (row thread prompt)
  "Send PROMPT to the chosen side chat for ROW, creating one if needed."
  (let* ((parent (car row))
         (choice (gethash parent herdr-ide-side--selected)))
    (when (gethash parent herdr-ide-side--starting)
      (user-error "The side chat for %s is starting. Try again once it is ready" parent))
    (let* ((children (herdr-ide-side--children parent (herdr-ide--entries)))
           (pane (cond
                  ((consp choice) nil) ; Explicit request for a new topic.
                  ((stringp choice)
                   (or (car (assoc choice children))
                       (user-error "Selected side chat has closed. Use M-x herdr-ide-side-chats to choose again")))
                  ((cdr children)
                   (let ((options (herdr-ide-side--choices children)))
                     (cdr (assoc (completing-read "Continue side chat: " options nil t) options))))
                  (t (caar children)))))
      (if pane
          (progn
            (herdr-ide--prompt pane prompt)
            (puthash parent pane herdr-ide-side--selected)
            pane)
        (herdr-ide-side--start row thread prompt
                                 (if (consp choice) (cdr choice)
                                   (herdr-ide-thread-question thread)))))))

(provide 'herdr-ide-side)
