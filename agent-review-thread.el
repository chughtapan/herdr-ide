;;; agent-review-thread.el --- Inline review for Herdr panes -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'json)
(require 'button)
(require 'ediff)

(cl-defstruct agent-review-thread root pane name question anchor excerpt overlay
              directory answer problem base file replacement decision send-failed side)

(defcustom agent-review-reply-directory nil
  "Shared local directory for private review exchanges.
Nil uses Emacs's temporary directory. Set this to an existing directory
writable by both Emacs and your Herdr agents if their sandboxes require it."
  :type '(choice (const :tag "System temporary directory" nil) directory)
  :group 'applications)

(defvar agent-review--threads nil)
(defvar agent-review--reply-timer nil)

(defun agent-review--upgrade-thread (thread)
  "Preserve a review created before the side-chat fields were added."
  (if (/= (length thread) 15) thread
    (let ((upgraded (make-agent-review-thread)))
      (cl-loop for index from 1 below (length thread)
               do (aset upgraded index (aref thread index)))
      upgraded)))

(setq agent-review--threads (mapcar #'agent-review--upgrade-thread agent-review--threads))

(defun agent-review--anchored-p (thread)
  (let ((ov (agent-review-thread-overlay thread)))
    (when-let* ((buf (overlay-buffer ov)))
      (with-current-buffer buf
        (save-restriction
          (widen)
          (and (equal (buffer-substring-no-properties (overlay-start ov) (overlay-end ov))
                      (agent-review-thread-excerpt thread))
               (or (not (derived-mode-p 'magit-mode))
                   (equal (ignore-errors
                            (agent-review--anchor (overlay-start ov) (overlay-end ov)
                                                  (agent-review-thread-root thread)))
                          (agent-review-thread-anchor thread)))))))))

(defun agent-review--after-source-change (&rest _)
  (dolist (thread agent-review--threads)
    (let ((ov (agent-review-thread-overlay thread)))
      (when (and (eq (overlay-buffer ov) (current-buffer))
                 (not (agent-review--anchored-p thread)))
        (delete-overlay ov)))))

(defun agent-review--preview (thread)
  (unless (stringp (agent-review-thread-replacement thread))
    (user-error "This reply has no proposed edit"))
  (require 'claude-code-ide-mcp-handlers)
  (let* ((coding-system-for-write 'utf-8-unix)
         (snapshot (make-temp-file "herdr-original-" nil
                                   (file-name-extension (agent-review-thread-file thread) t)
                                   (agent-review-thread-base thread)))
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
                           snapshot (agent-review-thread-replacement thread)
                           (format "Herdr proposal: %s" (file-name-nondirectory
                                                        (agent-review-thread-file thread)))))
            (dolist (buf (list (car buffers) (cdr buffers)))
              (with-current-buffer buf (setq buffer-read-only t)))
            (prog1 (ediff-buffers (car buffers) (cdr buffers)
                                  (list (lambda ()
                                          (add-hook 'ediff-after-quit-hook-internal
                                                    #'clean nil t))))
              (setq started t)))
        (unless started (clean))))))

(defun agent-review--apply (thread)
  (unless (and (stringp (agent-review-thread-replacement thread))
               (null (agent-review-thread-decision thread)))
    (user-error "No open proposal"))
  (let ((file (agent-review-thread-file thread)))
    (unless (file-regular-p file) (user-error "Original file is missing"))
    (with-current-buffer (find-file-noselect file)
      (save-restriction
        (widen)
        (unless (and (verify-visited-file-modtime (current-buffer))
                     (equal (buffer-substring-no-properties (point-min) (point-max))
                            (agent-review-thread-base thread)))
          (user-error "File changed since this proposal was requested. Request a new proposal"))
        (let ((target (current-buffer)))
          (with-temp-buffer
            (insert (agent-review-thread-replacement thread))
            (let ((candidate (current-buffer)))
              (with-current-buffer target
                (atomic-change-group (replace-buffer-contents candidate))))))))
    (setf (agent-review-thread-decision thread) 'applied)
    (message "Applied to %s. Save the buffer when ready" file)))

(defun agent-review--show-thread (thread)
  ;; Buttons created before a live reload can still hold the original record.
  (when (= (length thread) 15)
    (setq thread (or (cl-find (agent-review-thread-directory thread) agent-review--threads
                              :key #'agent-review-thread-directory :test #'equal)
                     (agent-review--upgrade-thread thread))))
  (with-help-window "*Herdr review*"
    (with-current-buffer standard-output
      (insert (agent-review-thread-name thread) "   " (agent-review-thread-anchor thread)
              "\n\n" (agent-review-thread-excerpt thread) "\n\n"
              (agent-review-thread-question thread) "\n\n"
              (or (agent-review-thread-answer thread) (agent-review-thread-problem thread)
                  "Waiting for the agent to write its reply.") "\n\n")
      (when-let* ((parent (agent-review-thread-side thread)))
        (insert-text-button "Continue in side chat" 'follow-link t 'action
                            (lambda (_)
                              (let* ((pane (agent-review-thread-pane thread))
                                     (row (assoc pane (agent-review--entries))))
                                (unless (equal parent (agent-review-side--parent row))
                                  (user-error "This side chat is no longer live"))
                                (agent-review-attach pane))))
        (insert "   "))
      (when (agent-review--anchored-p thread)
        (insert-text-button "Visit selection" 'follow-link t 'action
                            (lambda (_)
                              (let ((ov (agent-review-thread-overlay thread)))
                                (if (agent-review--anchored-p thread)
                                    (progn (pop-to-buffer (overlay-buffer ov))
                                           (goto-char (overlay-start ov)))
                                  (user-error "Selection changed")))))
        (insert "   "))
      (when (stringp (agent-review-thread-replacement thread))
        (insert-text-button "Compare in Ediff" 'follow-link t 'action
                            (lambda (_) (agent-review--preview thread)))
        (if-let* ((decision (agent-review-thread-decision thread)))
            (insert (format "   %s" decision))
          (insert "   ")
          (insert-text-button "Apply to buffer" 'follow-link t 'action
                              (lambda (_) (agent-review--apply thread)
                                (agent-review--show-thread thread)))
          (insert "   ")
          (insert-text-button "Decline" 'follow-link t 'action
                              (lambda (_)
                                (unless (agent-review-thread-decision thread)
                                  (setf (agent-review-thread-decision thread) 'declined))
                                (agent-review--show-thread thread))))))))

(defun agent-review-read-reply ()
  "Read a question and its reply, including the original excerpt."
  (interactive)
  (let* ((root (agent-review--root))
         (choices (cl-loop for th in agent-review--threads
                           when (if (vc-git-root root) (equal root (agent-review-thread-root th))
                                  (string-prefix-p (agent-review-thread-root th) root))
                           collect (cons (format "%s · %s · %s" (agent-review-thread-name th)
                                                 (agent-review-thread-question th)
                                                 (file-name-nondirectory
                                                  (agent-review-thread-directory th))) th))))
    (unless choices (user-error "No review questions in this directory yet"))
    (agent-review--show-thread
     (cdr (if (cdr choices) (assoc (completing-read "Review question: " choices nil t) choices)
            (car choices))))))

(defun agent-review--receive (thread)
  (let ((path (expand-file-name "reply.json" (agent-review-thread-directory thread))))
    (when (and (not (agent-review-thread-answer thread)) (file-regular-p path))
      (condition-case err
          (let* ((payload (with-temp-buffer
                            (insert-file-contents path)
                            (json-parse-buffer :object-type 'alist)))
                 (answer (alist-get 'answer payload))
                 (replacement (alist-get 'replacement payload)))
            (unless (and (stringp answer) (not (string-blank-p answer)))
              (error "Expected a nonempty answer string"))
            (if (agent-review-thread-file thread)
                (unless (stringp replacement)
                  (error "Expected replacement text for this proposal"))
              (when replacement (error "Unexpected replacement text for a question")))
            (setf (agent-review-thread-answer thread) answer
                  (agent-review-thread-replacement thread) replacement
                  (agent-review-thread-problem thread) nil)
            (if (not (agent-review--anchored-p thread))
                (delete-overlay (agent-review-thread-overlay thread))
              (overlay-put (agent-review-thread-overlay thread) 'after-string
                           (propertize (format "\n%s › %s\n" (agent-review-thread-name thread)
                                               (if (agent-review-thread-side thread) "Side chat replied" answer))
                                       'face 'shadow
                                       'mouse-face 'highlight
                                       'help-echo "Click to review this reply"
                                       'keymap (let ((map (make-sparse-keymap)))
                                                 (define-key map [mouse-1]
                                                             (lambda (_event)
                                                               (interactive "e")
                                                               (agent-review--show-thread thread)))
                                                 map))))
            (delete-directory (agent-review-thread-directory thread) t)
            (message "%s replied. M-x agent-review-read-reply" (agent-review-thread-name thread)))
        (error
         (let ((problem (error-message-string err)))
           (unless (equal problem (agent-review-thread-problem thread))
             (setf (agent-review-thread-problem thread) problem)
             (message "Could not read review reply: %s" problem))))))))

(defun agent-review--poll-replies ()
  (mapc #'agent-review--receive agent-review--threads)
  (unless (seq-some (lambda (th) (not (or (agent-review-thread-answer th)
                                           (agent-review-thread-send-failed th)))) agent-review--threads)
    (when (timerp agent-review--reply-timer) (cancel-timer agent-review--reply-timer))
    (setq agent-review--reply-timer nil)))

(defun agent-review--cleanup-pending ()
  (dolist (thread agent-review--threads)
    (let ((dir (agent-review-thread-directory thread)))
      (when (and (not (agent-review-thread-answer thread)) (file-directory-p dir))
        (ignore-errors (delete-directory dir t))))))

(add-hook 'kill-emacs-hook #'agent-review--cleanup-pending)

(defun agent-review--request-review (question choose proposal)
  (when (string-blank-p question) (user-error "Enter a question"))
  (let* ((row (agent-review--review-recipient (agent-review--root) choose))
         (root (agent-review--pane-root row))
         (beg (if (use-region-p) (region-beginning) (line-beginning-position)))
         (end (if (use-region-p) (region-end) (line-end-position)))
         (anchor (agent-review--anchor beg end root))
         (excerpt (buffer-substring-no-properties beg end))
         (file (and proposal (or buffer-file-name
                                 (save-excursion (goto-char beg)
                                                 (expand-file-name (magit-current-file) root)))))
         (base (when file
                 (unless (and (file-regular-p file) (file-in-directory-p file root))
                   (user-error "Select an existing text file in this directory"))
                 (with-current-buffer (find-file-noselect file)
                   (save-restriction (widen)
                                     (buffer-substring-no-properties (point-min) (point-max)))))))
    (when (string-blank-p excerpt) (user-error "Select some code"))
    (let* ((dir (make-temp-file (expand-file-name "herdr-review-"
                                                 (or agent-review-reply-directory temporary-file-directory)) t))
           (reply (expand-file-name "reply.json" dir))
           (ov (make-overlay beg end nil t nil))
           (thread (make-agent-review-thread :root root :pane (car row) :name (aref (cadr row) 0)
                                             :question question :anchor anchor :excerpt excerpt
                                             :directory dir :overlay ov :file file :base base))
           (submitted nil))
      (unwind-protect
          (progn
            (when proposal
              (let ((coding-system-for-write 'utf-8-unix))
                (write-region base nil (expand-file-name "original.txt" dir) nil 'silent)))
            (let ((prompt (concat question "\n\n" anchor "\n" excerpt
                     "\n\nEmacs review request. Leave project files unchanged. "
                     "Write a UTF-8 JSON object with a nonempty string field \"answer\""
                     (if proposal
                         (format " and a string field \"replacement\" containing the complete proposed text of %s based on the snapshot %s"
                                 file (expand-file-name "original.txt" dir))
                       "")
                     ". Write to a temporary file, then rename it to " reply
                     ". If unable to write the reply, explain in this pane.")))
              (if (and (not proposal) agent-review-questions-in-side-chats)
                  (setf (agent-review-thread-pane thread) (agent-review-side--send row thread prompt)
                        (agent-review-thread-side thread) (car row))
                (agent-review--prompt (car row) prompt)))
            (setq submitted t)
            (push thread agent-review--threads)
            (puthash root (car row) agent-review--review-panes)
            (add-hook 'after-change-functions #'agent-review--after-source-change nil t)
            (unless (timerp agent-review--reply-timer)
              (setq agent-review--reply-timer (run-at-time 1 1 #'agent-review--poll-replies)))
            thread)
        (unless submitted (delete-overlay ov) (delete-directory dir t))))))

(defun agent-review-ask (question &optional choose)
  "Ask the Herdr agent about this region or line and show its reply inline."
  (interactive (list (read-string "Ask about this code: ") current-prefix-arg))
  (agent-review--request-review question choose nil))

(defun agent-review-propose (question &optional choose)
  "Ask for a single-file edit to review in Ediff before applying."
  (interactive (list (read-string "What change should the agent propose? ") current-prefix-arg))
  (agent-review--request-review question choose t))

(provide 'agent-review-thread)
;;; agent-review-thread.el ends here
