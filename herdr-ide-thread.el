;;; herdr-ide-thread.el --- Inline review for Herdr panes -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'json)
(require 'button)
(require 'ediff)

(cl-defstruct herdr-ide-thread root pane name question anchor excerpt overlay
              directory answer problem base file replacement decision send-failed side)

(defcustom herdr-ide-reply-directory nil
  "Shared local directory for private review exchanges.
Nil uses Emacs's temporary directory. Set this to an existing directory
writable by both Emacs and your Herdr agents if their sandboxes require it."
  :type '(choice (const :tag "System temporary directory" nil) directory)
  :group 'applications)

(defvar herdr-ide--threads nil)
(defvar herdr-ide--reply-timer nil)

(defun herdr-ide--upgrade-thread (thread)
  "Preserve a review created before the side-chat fields were added."
  (if (/= (length thread) 15) thread
    (let ((upgraded (make-herdr-ide-thread)))
      (cl-loop for index from 1 below (length thread)
               do (aset upgraded index (aref thread index)))
      upgraded)))

(setq herdr-ide--threads (mapcar #'herdr-ide--upgrade-thread herdr-ide--threads))

(defun herdr-ide--anchored-p (thread)
  (let ((ov (herdr-ide-thread-overlay thread)))
    (when-let* ((buf (overlay-buffer ov)))
      (with-current-buffer buf
        (save-restriction
          (widen)
          (and (equal (buffer-substring-no-properties (overlay-start ov) (overlay-end ov))
                      (herdr-ide-thread-excerpt thread))
               (or (not (derived-mode-p 'magit-mode))
                   (equal (ignore-errors
                            (herdr-ide--anchor (overlay-start ov) (overlay-end ov)
                                                  (herdr-ide-thread-root thread)))
                          (herdr-ide-thread-anchor thread)))))))))

(defun herdr-ide--after-source-change (&rest _)
  (dolist (thread herdr-ide--threads)
    (let ((ov (herdr-ide-thread-overlay thread)))
      (when (and (eq (overlay-buffer ov) (current-buffer))
                 (not (herdr-ide--anchored-p thread)))
        (delete-overlay ov)))))

(defun herdr-ide--preview (thread)
  (unless (stringp (herdr-ide-thread-replacement thread))
    (user-error "This reply has no proposed edit"))
  (require 'claude-code-ide-mcp-handlers)
  (let* ((coding-system-for-write 'utf-8-unix)
         (snapshot (make-temp-file "herdr-original-" nil
                                   (file-name-extension (herdr-ide-thread-file thread) t)
                                   (herdr-ide-thread-base thread)))
         (enable-local-variables nil)
         (enable-local-eval nil)
         buffers started)
    (cl-labels ((clean ()
                  (dolist (buf (and buffers (list (car buffers) (cdr buffers))))
                    (when (buffer-live-p buf) (kill-buffer buf)))
                  (when (file-exists-p snapshot) (delete-file snapshot))))
      (unwind-protect
          (progn
            (setq buffers (claude-code-ide-mcp--create-diff-buffers
                           snapshot (herdr-ide-thread-replacement thread)
                           (format "Herdr proposal: %s" (file-name-nondirectory
                                                        (herdr-ide-thread-file thread)))))
            (dolist (buf (list (car buffers) (cdr buffers)))
              (with-current-buffer buf (setq buffer-read-only t)))
            (prog1 (ediff-buffers (car buffers) (cdr buffers)
                                  (list (lambda ()
                                          (add-hook 'ediff-after-quit-hook-internal
                                                    #'clean nil t))))
              (setq started t)))
        (unless started (clean))))))

(defun herdr-ide--apply (thread)
  (unless (and (stringp (herdr-ide-thread-replacement thread))
               (null (herdr-ide-thread-decision thread)))
    (user-error "No open proposal"))
  (let ((file (herdr-ide-thread-file thread)))
    (unless (file-regular-p file) (user-error "Original file is missing"))
    (with-current-buffer (find-file-noselect file)
      (save-restriction
        (widen)
        (unless (and (verify-visited-file-modtime (current-buffer))
                     (equal (buffer-substring-no-properties (point-min) (point-max))
                            (herdr-ide-thread-base thread)))
          (user-error "File changed since this proposal was requested. Request a new proposal"))
        (let ((target (current-buffer)))
          (with-temp-buffer
            (insert (herdr-ide-thread-replacement thread))
            (let ((candidate (current-buffer)))
              (with-current-buffer target
                (atomic-change-group (replace-buffer-contents candidate))))))))
    (setf (herdr-ide-thread-decision thread) 'applied)
    (message "Applied to %s. Save the buffer when ready" file)))

(defun herdr-ide--show-thread (thread)
  ;; Buttons created before a live reload can still hold the original record.
  (when (= (length thread) 15)
    (setq thread (or (cl-find (herdr-ide-thread-directory thread) herdr-ide--threads
                              :key #'herdr-ide-thread-directory :test #'equal)
                     (herdr-ide--upgrade-thread thread))))
  (with-help-window "*Herdr review*"
    (with-current-buffer standard-output
      (insert (herdr-ide-thread-name thread) "   " (herdr-ide-thread-anchor thread)
              "\n\n" (herdr-ide-thread-excerpt thread) "\n\n"
              (herdr-ide-thread-question thread) "\n\n"
              (or (herdr-ide-thread-answer thread) (herdr-ide-thread-problem thread)
                  "Waiting for the agent to write its reply.") "\n\n")
      (when-let* ((parent (herdr-ide-thread-side thread)))
        (insert-text-button "Continue in side chat" 'follow-link t 'action
                            (lambda (_)
                              (let* ((pane (herdr-ide-thread-pane thread))
                                     (row (assoc pane (herdr-ide--entries))))
                                (unless (equal parent (herdr-ide-side--parent row))
                                  (user-error "This side chat is no longer live"))
                                (herdr-ide-attach pane))))
        (insert "   "))
      (when (herdr-ide--anchored-p thread)
        (insert-text-button "Visit selection" 'follow-link t 'action
                            (lambda (_)
                              (let ((ov (herdr-ide-thread-overlay thread)))
                                (if (herdr-ide--anchored-p thread)
                                    (progn (pop-to-buffer (overlay-buffer ov))
                                           (goto-char (overlay-start ov)))
                                  (user-error "Selection changed")))))
        (insert "   "))
      (when (stringp (herdr-ide-thread-replacement thread))
        (insert-text-button "Compare in Ediff" 'follow-link t 'action
                            (lambda (_) (herdr-ide--preview thread)))
        (if-let* ((decision (herdr-ide-thread-decision thread)))
            (insert (format "   %s" decision))
          (insert "   ")
          (insert-text-button "Apply to buffer" 'follow-link t 'action
                              (lambda (_) (herdr-ide--apply thread)
                                (herdr-ide--show-thread thread)))
          (insert "   ")
          (insert-text-button "Decline" 'follow-link t 'action
                              (lambda (_)
                                (unless (herdr-ide-thread-decision thread)
                                  (setf (herdr-ide-thread-decision thread) 'declined))
                                (herdr-ide--show-thread thread))))))))

(defun herdr-ide-read-reply ()
  "Read a question and its reply, including the original excerpt."
  (interactive)
  (let* ((root (herdr-ide--root))
         (choices (cl-loop for th in herdr-ide--threads
                           when (if (vc-git-root root) (equal root (herdr-ide-thread-root th))
                                  (string-prefix-p (herdr-ide-thread-root th) root))
                           collect (cons (format "%s · %s · %s" (herdr-ide-thread-name th)
                                                 (herdr-ide-thread-question th)
                                                 (file-name-nondirectory
                                                  (herdr-ide-thread-directory th))) th))))
    (unless choices (user-error "No review questions in this directory yet"))
    (herdr-ide--show-thread
     (cdr (if (cdr choices) (assoc (completing-read "Review question: " choices nil t) choices)
            (car choices))))))

(defun herdr-ide--receive (thread)
  (let ((path (expand-file-name "reply.json" (herdr-ide-thread-directory thread))))
    (when (and (not (herdr-ide-thread-answer thread)) (file-regular-p path))
      (condition-case err
          (let* ((payload (with-temp-buffer
                            (insert-file-contents path)
                            (json-parse-buffer :object-type 'alist)))
                 (answer (alist-get 'answer payload))
                 (replacement (alist-get 'replacement payload)))
            (unless (and (stringp answer) (not (string-blank-p answer)))
              (error "Expected a nonempty answer string"))
            (if (herdr-ide-thread-file thread)
                (unless (stringp replacement)
                  (error "Expected replacement text for this proposal"))
              (when replacement (error "Unexpected replacement text for a question")))
            (setf (herdr-ide-thread-answer thread) answer
                  (herdr-ide-thread-replacement thread) replacement
                  (herdr-ide-thread-problem thread) nil)
            (if (not (herdr-ide--anchored-p thread))
                (delete-overlay (herdr-ide-thread-overlay thread))
              (overlay-put (herdr-ide-thread-overlay thread) 'after-string
                           (propertize (format "\n%s › %s\n" (herdr-ide-thread-name thread)
                                               (truncate-string-to-width (string-join (split-string answer nil t) " ") 120 nil nil "…"))
                                       'face 'shadow
                                       'mouse-face 'highlight
                                       'help-echo "Click to review this reply"
                                       'keymap (let ((map (make-sparse-keymap)))
                                                 (define-key map [mouse-1]
                                                             (lambda (_event)
                                                               (interactive "e")
                                                               (herdr-ide--show-thread thread)))
                                                 map))))
            (delete-directory (herdr-ide-thread-directory thread) t)
            (message "%s replied%s" (herdr-ide-thread-name thread)
                     (if (herdr-ide--anchored-p thread) "" ". Read it with M-x herdr-ide-read-reply")))
        (error
         (let ((problem (error-message-string err)))
           (unless (equal problem (herdr-ide-thread-problem thread))
             (setf (herdr-ide-thread-problem thread) problem)
             (message "Could not read review reply: %s" problem))))))))

(defun herdr-ide--poll-replies ()
  (mapc #'herdr-ide--receive herdr-ide--threads)
  (unless (seq-some (lambda (th) (not (or (herdr-ide-thread-answer th)
                                           (herdr-ide-thread-send-failed th)))) herdr-ide--threads)
    (when (timerp herdr-ide--reply-timer) (cancel-timer herdr-ide--reply-timer))
    (setq herdr-ide--reply-timer nil)))

(defun herdr-ide--cleanup-pending ()
  (dolist (thread herdr-ide--threads)
    (let ((dir (herdr-ide-thread-directory thread)))
      (when (and (not (herdr-ide-thread-answer thread)) (file-directory-p dir))
        (ignore-errors (delete-directory dir t))))))

(add-hook 'kill-emacs-hook #'herdr-ide--cleanup-pending)

(defun herdr-ide--native-diff-p (row file)
  "Whether this pane has a connected Claude IDE for the saved version of FILE."
  (and (string-match-p "claude" (downcase (aref (cadr row) 1)))
       (bound-and-true-p claude-code-ide-use-ide-diff)
       (featurep 'claude-code-ide-mcp)
       (when-let* ((session (claude-code-ide-mcp--get-session-by-id (concat "herdr/" (car row)))))
         (and (claude-code-ide-mcp-session-client session)
              (with-current-buffer (find-file-noselect file)
                (and (not (buffer-modified-p))
                     (verify-visited-file-modtime (current-buffer))))))))

(cl-defun herdr-ide--request-review (question choose proposal)
  (when (string-blank-p question) (user-error "Enter a question"))
  (let* ((row (herdr-ide--review-recipient (herdr-ide--root) choose))
         (root (herdr-ide--pane-root row))
         (beg (if (use-region-p) (region-beginning) (line-beginning-position)))
         (end (if (use-region-p) (region-end) (line-end-position)))
         (anchor (herdr-ide--anchor beg end root))
         (excerpt (buffer-substring-no-properties beg end))
         (file (and proposal (or buffer-file-name
                                 (save-excursion (goto-char beg)
                                                 (expand-file-name (magit-current-file) root))))))
    (when (string-blank-p excerpt) (user-error "Select some code"))
    (when (and file (not (and (file-regular-p file) (file-in-directory-p file root))))
      (user-error "Select an existing text file in this directory"))
    ;; Native edits follow Claude's permissions, which can allow immediate writes.
    ;; Keep unattended callers and unsaved buffers on the snapshot path.
    (when (and (eq proposal 'interactive) (herdr-ide--native-diff-p row file)
               (y-or-n-p (format "Let Claude edit %s under its current permissions? (n: preview in buffer) "
                                 (file-name-nondirectory file))))
      (herdr-ide--prompt
       (car row)
       (concat question "\n\n" anchor "\n" excerpt
               "\n\nRequest this single-file edit through the connected Claude IDE for review."
               " If IDE review is unavailable, explain in this pane and leave the file unchanged."))
      (herdr-ide--remember-review-pane row)
      (cl-return-from herdr-ide--request-review
        (message "Sent to %s for Claude IDE review" (aref (cadr row) 0))))
    (let* ((base (when file
                     (with-current-buffer (find-file-noselect file)
                       (save-restriction
                         (widen)
                         (buffer-substring-no-properties (point-min) (point-max))))))
           (dir (make-temp-file (expand-file-name "herdr-review-"
                                                 (or herdr-ide-reply-directory temporary-file-directory)) t))
           (reply (expand-file-name "reply.json" dir))
           (ov (make-overlay beg end nil t nil))
           (thread (make-herdr-ide-thread :root root :pane (car row) :name (aref (cadr row) 0)
                                             :question question :anchor anchor :excerpt excerpt
                                             :directory dir :overlay ov :file file :base base))
           (submitted nil))
      (unwind-protect
          (progn
            (when file
              (let ((coding-system-for-write 'utf-8-unix))
                (write-region base nil (expand-file-name "original.txt" dir) nil 'silent)))
            (let ((prompt (concat question "\n\n" anchor "\n" excerpt
                     "\n\nEmacs review request. Leave project files unchanged. "
                     "Write a UTF-8 JSON object with a nonempty string field \"answer\""
                     (if file
                         (format " and a string field \"replacement\" containing the complete proposed text of %s based on the snapshot %s"
                                 file (expand-file-name "original.txt" dir))
                       "")
                     ". Write to a temporary file, then rename it to " reply
                     ". If unable to write the reply, explain in this pane.")))
              (if (and (not file) herdr-ide-questions-in-side-chats)
                  (setf (herdr-ide-thread-pane thread) (herdr-ide-side--send row thread prompt)
                        (herdr-ide-thread-side thread) (car row))
                (herdr-ide--prompt (car row) prompt)))
            (setq submitted t)
            (push thread herdr-ide--threads)
            (puthash root (car row) herdr-ide--review-panes)
            (add-hook 'after-change-functions #'herdr-ide--after-source-change nil t)
            (unless (timerp herdr-ide--reply-timer)
              (setq herdr-ide--reply-timer (run-at-time 1 1 #'herdr-ide--poll-replies)))
            thread)
        (unless submitted (delete-overlay ov) (delete-directory dir t))))))


(defun herdr-ide-ask (question &optional choose)
  "Ask the Herdr agent about this region or line and show its reply inline."
  (interactive (list (read-string "Ask about this code: ") current-prefix-arg))
  (herdr-ide--request-review question choose nil))

(defun herdr-ide-propose (question &optional choose)
  "Ask for a single-file edit to review in Ediff before applying."
  (interactive (list (read-string "What change should the agent propose? ") current-prefix-arg))
  (herdr-ide--request-review question choose (if (called-interactively-p 'interactive) 'interactive t)))

(provide 'herdr-ide-thread)
;;; herdr-ide-thread.el ends here
