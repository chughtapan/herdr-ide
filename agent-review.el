;;; agent-review.el --- Review background Herdr agents in Emacs -*- lexical-binding: t; -*-

;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (treemacs "0") (vterm "0") (magit "0") (websocket "1.12") (transient "0.9.0"))
;; Keywords: tools, processes

;;; Commentary:
;; Manage local Herdr agents in Treemacs and review their changes in Emacs.

;;; Code:

;;;###autoload (autoload 'agent-review-ask "agent-review" nil t)
;;;###autoload (autoload 'agent-review-propose "agent-review" nil t)
;;;###autoload (autoload 'agent-review-read-reply "agent-review" nil t)
;;;###autoload (autoload 'agent-review-side-chats "agent-review" nil t)
;;;###autoload (with-eval-after-load 'treemacs (require 'agent-review))

(require 'subr-x)
(require 'json)
(require 'seq)
(require 'cl-lib)
(require 'help-mode)
(require 'tabulated-list)
(require 'vc-git)

(declare-function magit-current-file "magit-git" ())

(let ((vendor (expand-file-name "lisp"
                                (file-name-directory (or load-file-name buffer-file-name)))))
  (when (file-directory-p vendor)
    (add-to-list 'load-path vendor)))

;;;; Source selections and review drafts

(defun agent-review--root (&optional directory)
  "Return the Git worktree or the ordinary directory containing the file."
  (let ((dir (or directory (and buffer-file-name (file-name-directory buffer-file-name))
                 default-directory)))
    (file-name-as-directory (file-truename (or (vc-git-root dir) dir)))))

(defun agent-review--draft (root)
  (let* ((name (format "*Agent review %s*" (abbreviate-file-name root)))
         (buffer (get-buffer name)))
    (or buffer
        (with-current-buffer (get-buffer-create name)
          (text-mode)
          (setq default-directory root)
          (insert (format "Review questions for %s\n" (abbreviate-file-name root)))
          (current-buffer)))))

(defun agent-review--anchor (beg end root)
  (cond
   ((derived-mode-p 'magit-mode)
    (save-excursion
      (goto-char beg)
      (beginning-of-line)
      (let ((file (magit-current-file)))
        (unless (and file (looking-at-p "^[-+ ]"))
          (user-error "Select lines inside a displayed diff hunk"))
        (let ((header (save-excursion
                        (unless (and (re-search-backward "^\\(?:@@\\|[^ +@-]\\)" nil t)
                                     (looking-at "^@@ .*? @@.*$"))
                          (user-error "No unified diff hunk at point"))
                        (match-string-no-properties 0))))
          (while (< (point) end)
            (unless (and (looking-at-p "^[-+ ]")
                         (equal file (magit-current-file)))
              (user-error "Select lines within a single hunk"))
            (forward-line 1))
          (format "%s  %s" file header)))))
   (buffer-file-name
    (format "%s lines %d–%d%s"
            (file-relative-name buffer-file-name root)
            (line-number-at-pos beg t)
            (line-number-at-pos (max beg (1- end)) t)
            (if (buffer-modified-p) " (unsaved buffer)" "")))
   (t (user-error "Select source text or lines in a Magit hunk"))))

;;;###autoload
(defun agent-review-comment (question)
  "Append QUESTION about the region or current line to the worktree draft."
  (interactive (list (read-string "Review question: ")))
  (when (string-blank-p question) (user-error "Enter a question"))
  (let* ((root (agent-review--root))
         (beg (if (use-region-p) (region-beginning) (line-beginning-position)))
         (end (if (use-region-p) (region-end) (line-end-position)))
         (excerpt (buffer-substring-no-properties beg end))
         (anchor (agent-review--anchor beg end root)))
    (when (string-blank-p excerpt) (user-error "Select some text"))
    (with-current-buffer (agent-review--draft root)
      (goto-char (point-max))
      (insert "\n" anchor "\n"
              (replace-regexp-in-string "^" "    " excerpt)
              "\n" question "\n"))
    (message "Question added.  M-x agent-review-open to read the draft")))

;;;###autoload
(defun agent-review-open ()
  "Open this worktree's editable review draft."
  (interactive)
  (pop-to-buffer (agent-review--draft (agent-review--root))))

;;;###autoload
(defun agent-review-copy ()
  "Copy the current worktree's draft for an existing agent prompt."
  (interactive)
  (let* ((root (agent-review--root))
         (draft (agent-review--draft root)))
    (with-current-buffer draft
      (kill-new (buffer-substring-no-properties (point-min) (point-max))))
    (message "Review copied.  Yank it into the intended agent's prompt")))

(declare-function vterm "vterm" (&optional arg))
(declare-function magit-status "magit-status" (&optional directory cache))
(defvar vterm-shell)
(defvar vterm-min-window-width)
(defvar vterm-buffer-name-string)
(defvar vterm-kill-buffer-on-exit)
(defvar agent-review-herdr-program
  (or (executable-find "herdr")
      (let ((local (expand-file-name "~/.local/bin/herdr")))
        (and (file-executable-p local) local))
      "herdr")
  "Classic Herdr executable used for the dashboard and console.")

;;;; Herdr transport and agent roster

(defun agent-review--cli (&rest args)
  (with-temp-buffer
    (let ((status (apply #'process-file agent-review-herdr-program nil
                         (list t t) nil args)))
      (unless (equal status 0)
        (user-error "Herdr: %s" (string-trim (buffer-string))))
      (buffer-string))))

(defun agent-review--result (&rest args)
  (alist-get 'result (json-parse-string (apply #'agent-review--cli args)
                                        :object-type 'alist :array-type 'list
                                        :null-object nil)))

(defvar-local agent-review--pane-id nil)
(defvar agent-review--roster nil)
(defvar agent-review--offline nil)

(defun agent-review--snapshot (response)
  "Extract the session snapshot from Herdr CLI RESPONSE."
  (let ((result (or (alist-get 'result response) response)))
    (or (alist-get 'snapshot result) result)))

(defun agent-review--location-label (id records key fallback)
  (let ((record (seq-find (lambda (item) (equal id (alist-get key item))) records)))
    (or (alist-get 'label record)
        (and (alist-get 'number record) (format "%s %s" fallback (alist-get 'number record)))
        id "")))

(defun agent-review--format-entries (agents &optional snapshot)
  (mapcar (lambda (agent)
            (let* ((id (alist-get 'pane_id agent))
                   (name (seq-find (lambda (value)
                                     (and (stringp value) (not (string-blank-p value))))
                                   (list (alist-get 'name agent)
                                         (alist-get 'terminal_title_stripped agent)
                                         (alist-get 'title agent) id))))
              (list id (vector name (or (alist-get 'display_agent agent)
                                        (alist-get 'agent agent) "")
                               (or (alist-get 'agent_status agent) "")
                               id (or (alist-get 'foreground_cwd agent) (alist-get 'cwd agent) "")
                               (agent-review--location-label (alist-get 'workspace_id agent)
                                                             (alist-get 'workspaces snapshot)
                                                             'workspace_id "Space")
                               (agent-review--location-label (alist-get 'tab_id agent)
                                                             (alist-get 'tabs snapshot)
                                                             'tab_id "Tab")))))
          agents))

(defun agent-review--buffer-label (row)
  (format "*Herdr: %s*" (aref (cadr row) 0)))

(defun agent-review--row-directory (row)
  (when-let* ((fields (cadr row))
              (dir (aref fields 4))
              ((file-name-absolute-p dir))
              ((not (file-remote-p dir)))
              ((file-directory-p dir)))
    (file-name-as-directory (expand-file-name dir))))

(defun agent-review--remember (rows)
  (setq agent-review--offline nil agent-review--roster rows)
  (dolist (buffer (buffer-list))
    (when-let* ((id (buffer-local-value 'agent-review--pane-id buffer))
                (row (assoc id rows)))
      (with-current-buffer buffer
        (when-let* ((dir (agent-review--row-directory row)))
          (setq default-directory dir))
        (let ((label (agent-review--buffer-label row)))
          (unless (or (equal (buffer-name) label) (get-buffer label))
            (rename-buffer label))))))
  rows)

(defun agent-review--entries ()
  (let ((snapshot (agent-review--snapshot (agent-review--result "api" "snapshot"))))
    (agent-review--remember (agent-review--format-entries (alist-get 'agents snapshot) snapshot))))

(defun agent-review--pick ()
  (let ((choices (mapcar (lambda (row)
                           (cons (string-join (append (cadr row) nil) "  ")
                                 (car row)))
                         (agent-review--entries))))
    (unless choices (user-error "No agents yet.  Run M-x agent-review-start"))
    (cdr (assoc (completing-read "Herdr agent: " choices nil t) choices))))

;;;; Review routing

(defvar agent-review--review-panes (make-hash-table :test #'equal)
  "Most recently opened Herdr review pane per worktree.")

(defun agent-review--pane-root (row)
  (when-let* ((dir (agent-review--row-directory row)))
    (agent-review--root dir)))

(defun agent-review--remember-review-pane (row)
  (when-let* ((root (agent-review--pane-root row)))
    (puthash root (car row) agent-review--review-panes)))

(defun agent-review--review-recipient (directory choose)
  (let* ((live (seq-remove #'agent-review-side--parent (agent-review--entries)))
         (roots (delq nil (mapcar #'agent-review--pane-root live)))
         (root (if (vc-git-root directory) directory
                 (car (sort (seq-filter (lambda (dir) (string-prefix-p dir directory)) roots)
                            (lambda (a b) (> (length a) (length b)))))))
         (rows (and root (seq-filter (lambda (row) (equal root (agent-review--pane-root row)))
                                     live)))
         (last (assoc (gethash root agent-review--review-panes) rows))
         (row (cond ((null rows) (user-error "No live Herdr agent for %s. Start one in this directory or visit a file in its checkout" directory))
                    ((and last (not choose)) last)
                    ((null (cdr rows)) (car rows))
                    (t (let ((choices
                              (mapcar (lambda (r)
                                        (cons (format "%s (%s, %s)" (aref (cadr r) 0)
                                                      (aref (cadr r) 1) (car r)) r))
                                      rows)))
                         (cdr (assoc (completing-read "Review agent: " choices nil t)
                                     choices)))))))
    row))

(load (expand-file-name "agent-review-thread.el"
                        (file-name-directory (or load-file-name buffer-file-name))) nil t)

(load (expand-file-name "agent-review-side.el"
                        (file-name-directory (or load-file-name buffer-file-name))) nil t)

(defun agent-review--target ()
  (or (and (derived-mode-p 'agent-review-agents-mode) (tabulated-list-get-id))
      (agent-review--pick)))

(defun agent-review--prompt (pane text)
  (when (string-blank-p text) (user-error "Enter a task or question"))
  (agent-review--cli "agent" "prompt" pane text)
  (message "Herdr accepted the prompt for %s" pane))

(defun agent-review-prompt (pane text)
  "Send TEXT to Herdr agent PANE."
  (interactive (let ((pane (agent-review--target)))
                 (list pane (read-string (format "Prompt for %s: " pane)))))
  (agent-review--prompt pane text))

(defun agent-review-submit (pane)
  "Pick an agent and send the current review draft to PANE."
  (interactive (list (agent-review--pick)))
  (unless (eq (current-buffer) (agent-review--draft (agent-review--root)))
    (user-error "Open the review draft with M-x agent-review-open first"))
  (agent-review--prompt pane (buffer-substring-no-properties (point-min) (point-max))))

(defun agent-review-output (pane)
  "Display recent output from Herdr agent PANE."
  (interactive (list (agent-review--target)))
  (let ((output (agent-review--cli "agent" "read" pane "--lines" "100"))
        (buffer (get-buffer-create (format "*Herdr output %s*" pane))))
    (with-current-buffer buffer
      (when-let* ((dir (agent-review--row-directory (assoc pane agent-review--roster))))
        (setq default-directory dir))
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert output)
        (special-mode)))
    (pop-to-buffer buffer)))

(defun agent-review-checkout ()
  "Open Magit in the selected agent's checkout."
  (interactive)
  (let* ((row (tabulated-list-get-entry)) (dir (and row (aref row 4))))
    (unless (and dir (file-name-absolute-p dir) (file-directory-p dir))
      (user-error "Select an agent with a local checkout"))
    (if (vc-git-root dir) (magit-status dir) (dired dir))))

;;;; Terminal attachments

(defun agent-review--adjust-terminal-size (proc windows)
  "Remember the dimensions vterm actually assigns to PROC."
  (let ((size (funcall (process-get proc 'agent-review-size-handler) proc windows)))
    (when size (process-put proc 'agent-review-rows (cdr size)))
    size))

(defun agent-review--fit-terminal ()
  "Synchronize the Herdr PTY with the terminal window after hiding its mode line."
  (when-let* ((proc (get-buffer-process (current-buffer)))
              ((process-live-p proc))
              (handler (process-get proc 'adjust-window-size-function)))
    (unless (eq handler #'agent-review--adjust-terminal-size)
      (process-put proc 'agent-review-size-handler handler)
      (process-put proc 'adjust-window-size-function #'agent-review--adjust-terminal-size))
    (when-let* ((windows (get-buffer-window-list (current-buffer) nil t))
                (size (agent-review--adjust-terminal-size proc windows)))
      (set-process-window-size proc (cdr size) (car size)))))

(defun agent-review--terminal (name directory &rest args)
  "Display a live Herdr client in NAME, starting in DIRECTORY with ARGS."
  (require 'vterm)
  (let ((existing (get-buffer name)))
    (if (and existing (get-buffer-process existing)
             (process-live-p (get-buffer-process existing)))
        (pop-to-buffer existing)
      (when existing (kill-buffer existing))
      (let* ((default-directory (or directory default-directory))
             (vterm-shell (mapconcat #'shell-quote-argument
                                     (cons agent-review-herdr-program args) " "))
             (vterm-kill-buffer-on-exit nil)
             (vterm-min-window-width 1)
             (buffer (vterm name)))
        (with-current-buffer buffer
          (setq-local mode-line-format nil
                      vterm-min-window-width 1
                      scroll-margin 0
                      hscroll-margin 0
                      line-spacing 0)
          (setq-local vterm-buffer-name-string nil)
          (setq-local vterm-kill-buffer-on-exit nil)
          (agent-review--fit-terminal))
        buffer))))

(defun agent-review-console ()
  "Open the full Herdr TUI with its workspace sidebar and pane layout."
  (interactive)
  (let ((buffer (agent-review--terminal "*Herdr console*" default-directory)))
    (with-current-buffer buffer (agent-review-pane-mode 1))
    buffer))

(defun agent-review--wheel (event)
  "Forward wheel EVENT to the Herdr attach client under the pointer."
  (interactive "e")
  (let* ((pos (event-start event))
         (window (posn-window pos))
         (xy (posn-col-row pos)))
    (when (windowp window)
      (with-current-buffer (window-buffer window)
        (if (bound-and-true-p vterm-copy-mode)
            (mwheel-scroll event)
          (when-let* ((proc (get-buffer-process (current-buffer)))
                      ((process-live-p proc)))
            (let ((up (memq (event-basic-type event) '(wheel-up mouse-4))))
              (process-send-string proc
                                   (format "\e[<%d;%d;%dM" (if up 64 65)
                                           (1+ (max 0 (car xy)))
                                           (1+ (max 0 (cdr xy))))))))))))

(load (expand-file-name "agent-review-links.el"
                        (file-name-directory (or load-file-name buffer-file-name))) nil t)
(declare-function agent-review-open-link "agent-review-links" (&optional mouse))
(declare-function agent-review-mouse-open-link "agent-review-links" (event))
(declare-function vterm-send-key "vterm" (key &optional shift meta ctrl accept-proc-output))
(defun agent-review-send-shift-left ()
  "Send Shift+Left to the live Herdr terminal."
  (interactive)
  (if (bound-and-true-p vterm-copy-mode)
      (let ((this-command-keys-shift-translated t)) (call-interactively #'left-char))
    (vterm-send-key "<left>" t)))

(defvar agent-review-pane-mode-map (make-sparse-keymap))
(keymap-set agent-review-pane-mode-map "S-<left>" #'agent-review-send-shift-left)
(keymap-set agent-review-pane-mode-map "C-x C-o" #'agent-review-open-link)
(keymap-set agent-review-pane-mode-map "<mouse-1>" #'agent-review-mouse-open-link)
(keymap-set agent-review-pane-mode-map "S-<down-mouse-1>" #'ignore)
(keymap-set agent-review-pane-mode-map "S-<mouse-1>" #'agent-review-mouse-open-link)
;; Also remove the old Page Up override from already-loaded keymaps.
(keymap-unset agent-review-pane-mode-map "<prior>" t)
(dolist (key '("<wheel-up>" "<wheel-down>" "<mouse-4>" "<mouse-5>"))
  (keymap-set agent-review-pane-mode-map key #'agent-review--wheel))

(define-minor-mode agent-review-pane-mode
  "Forward wheel events to the attached Herdr terminal."
  :lighter nil :keymap agent-review-pane-mode-map)

(defun agent-review-attach (pane)
  "Open Herdr's interactive attach client for PANE in an Emacs terminal."
  (interactive (list (agent-review--target)))
  (let* ((row (assoc pane agent-review--roster))
         (existing (seq-find (lambda (buffer)
                               (equal pane (buffer-local-value 'agent-review--pane-id buffer)))
                             (buffer-list)))
         (name (if existing (buffer-name existing)
                 (generate-new-buffer-name
                  (if row (agent-review--buffer-label row) (format "*Herdr: %s*" pane)))))
         (dir (agent-review--row-directory row))
         (buffer (agent-review--terminal name dir "agent" "attach" pane)))
    (with-current-buffer buffer
      (setq agent-review--pane-id pane)
      (when dir (setq default-directory dir))
      (agent-review-pane-mode 1))
    (if-let* ((parent (agent-review-side--parent row)))
        (progn (puthash parent pane agent-review-side--selected)
               (agent-review--remember-review-pane (assoc parent agent-review--roster)))
      (agent-review--remember-review-pane row))
    buffer))

;;;; Optional Claude IDE connection

(declare-function claude-code-ide--get-working-directory "claude-code-ide" ())
(declare-function claude-code-ide-mcp-create-session "claude-code-ide-mcp")
(declare-function claude-code-ide-mcp--stop-session "claude-code-ide-mcp")
(declare-function claude-code-ide-mcp--sessions-for-project "claude-code-ide-mcp")
(declare-function claude-code-ide-mcp-session-port "claude-code-ide-mcp")

(defvar-local agent-review--ide-session nil)

(defun agent-review-disconnect-ide ()
  "Close this attachment's Claude IDE endpoint.  Herdr owns the agent."
  (interactive)
  (when agent-review--ide-session
    (unwind-protect
        (claude-code-ide-mcp--stop-session agent-review--ide-session)
      (setq agent-review--ide-session nil))))

(defun agent-review-connect-ide ()
  "Offer an Emacs IDE endpoint to Claude in the current Herdr attachment."
  (interactive)
  (unless agent-review--pane-id
    (user-error "Open a Claude agent from Treemacs first"))
  (let* ((row (assoc agent-review--pane-id (agent-review--entries)))
         (dir (agent-review--row-directory row)))
    (unless (and dir (string-match-p "claude" (downcase (aref (cadr row) 1))))
      (user-error "Select a live Claude pane with a local working directory"))
    (unless (and (require 'claude-code-ide nil t)
                 (fboundp 'claude-code-ide-mcp-create-session)
                 (fboundp 'claude-code-ide-mcp--stop-session))
      (user-error "Install manzaltu/claude-code-ide.el with per-instance MCP support"))
    ;; Use the same project identity as the upstream selection commands.
    (let* ((default-directory dir)
           (root (claude-code-ide--get-working-directory))
           (id (concat "herdr/" agent-review--pane-id))
           (sessions (claude-code-ide-mcp--sessions-for-project root)))
      (unless (memq agent-review--ide-session sessions)
        (agent-review-disconnect-ide))
      (unless agent-review--ide-session
        (when sessions
          (user-error "An Emacs Claude IDE endpoint already serves this checkout"))
        (setq agent-review--ide-session
              (claude-code-ide-mcp-create-session root id (aref (cadr row) 0)))
        (add-hook 'kill-buffer-hook #'agent-review-disconnect-ide nil t))
      (message "In this Claude pane, use /ide and select Emacs (port %s)"
               (claude-code-ide-mcp-session-port agent-review--ide-session)))))

;;;; Starting and managing agents

(defun agent-review--start-command (name kind pane &optional args)
  "Build the Herdr launch command for a parent or a fork."
  ;; Codex's SessionStart hook needs the launching pane's environment.
  (when (equal kind "codex")
    (setq args (cons "--no-daemon" args)))
  (append (list agent-review-herdr-program "agent" "start" name "--kind" kind "--pane" pane)
          (when args (cons "--" args))))

(defun agent-review-start (dir kind name task)
  "Start a named agent in a fresh Herdr workspace at DIR, then send TASK."
  (interactive
   (list (read-directory-name "Agent directory: " default-directory nil t)
         (completing-read "Agent kind: " '("codex" "claude" "gemini" "opencode")
                          nil nil nil nil "codex")
         (read-string "Agent name: ") (read-string "Initial task: ")))
  (when (or (string-blank-p name) (string-blank-p kind) (string-blank-p task))
    (user-error "Enter an agent kind, name and initial task"))
  (unless (let ((case-fold-search nil))
            (string-match-p "\\`[a-z][a-z0-9_-]\\{0,31\\}\\'" name))
    (user-error "Start with a lowercase letter. Use up to 32 lowercase letters, digits, _ or -"))
  (let* ((workspace (agent-review--result "workspace" "create" "--cwd"
                                          (expand-file-name dir) "--no-focus"))
         (pane (alist-get 'pane_id (alist-get 'root_pane workspace))))
    (unless (stringp pane) (user-error "Herdr returned no root pane for the new workspace"))
    (let ((log (generate-new-buffer (format "*Herdr start %s*" name))))
      (make-process
       :name "herdr-start" :buffer log :noquery t :connection-type 'pipe
       :command (agent-review--start-command name kind pane)
       :sentinel
       (lambda (proc _event)
         (when (memq (process-status proc) '(exit signal))
           (if (not (and (eq (process-status proc) 'exit) (zerop (process-exit-status proc))))
               (progn (display-buffer log)
                      (message "Start failed in %s.  See %s" pane (buffer-name log)))
             (kill-buffer log)
             (condition-case err (agent-review--prompt pane task)
               (error (message "Agent started in %s. Task submission: %s"
                               pane (error-message-string err)))))
           (when-let* ((dashboard (get-buffer "*Herdr agents*")))
             (with-current-buffer dashboard (revert-buffer))))))
      (message "Starting %s in %s" name pane))))

(define-derived-mode agent-review-agents-mode tabulated-list-mode "Herdr agents"
  "Manage background agents in the current classic Herdr session."
  (setq tabulated-list-format [("Agent" 22 t) ("Kind" 12 t) ("Status" 12 t)
                               ("Pane" 12 t) ("Directory" 0 t)]
        tabulated-list-entries #'agent-review--entries)
  (setq-local header-line-format nil)
  (tabulated-list-init-header))

(dolist (pair '(("n" . agent-review-start) ("p" . agent-review-prompt)
                ("a" . agent-review-answer-request) ("RET" . agent-review-attach) ("o" . agent-review-output) ("m" . agent-review-checkout)
                ("t" . agent-review-console)))
  (keymap-set agent-review-agents-mode-map (car pair) (cdr pair)))

;;;###autoload
(defun agent-review-agents ()
  "Open the Herdr agent dashboard."
  (interactive)
  (pop-to-buffer (get-buffer-create "*Herdr agents*"))
  (agent-review-agents-mode)
  (condition-case err (tabulated-list-print t)
    (user-error (message "%s.  Press t to open Herdr, then return and press g"
                         (error-message-string err))))
  (setq-local mode-line-process "  n start  p prompt  RET attach  o output  m Magit  g refresh  t console"))

(defconst agent-review--tree-file
  (expand-file-name "agent-review-treemacs.el"
                    (file-name-directory (or load-file-name buffer-file-name))))

(with-eval-after-load 'treemacs
  (load agent-review--tree-file nil t))

;; Apply the terminal layout to attachments opened with earlier versions.
(dolist (buffer (buffer-list))
  (with-current-buffer buffer
    (when (derived-mode-p 'vterm-mode)
      (when (string-match "\\`\\*Herdr pane \\([^ *]+\\)\\*\\'" (buffer-name))
        (setq agent-review--pane-id (match-string 1 (buffer-name))))
      (when (or agent-review--pane-id (equal (buffer-name) "*Herdr console*"))
        (setq-local mode-line-format nil)
        (agent-review--fit-terminal)
        (agent-review-pane-mode 1)))))

;; Drop the indicator installed by earlier versions when reloading in place.
(setq global-mode-string (delq 'agent-review--request-label global-mode-string))
(force-mode-line-update t)

;;;; Attention requests and background updates

(defvar agent-review--notification-timer nil)
(defvar agent-review--notification-process nil)
(declare-function agent-review-tree--refresh "agent-review-treemacs" (rows))

(defun agent-review--pick-request ()
  "Visit a live agent that Herdr reports is waiting for input."
  (let* ((rows (seq-filter (lambda (row) (equal "blocked" (aref (cadr row) 2)))
                           (agent-review--entries)))
         (choices (mapcar (lambda (row)
                            (cons (format "%s (%s)" (aref (cadr row) 0) (car row))
                                  (car row)))
                          rows)))
    (unless choices (user-error "Herdr has no pending agent requests"))
    (if (cdr choices)
        (cdr (assoc (completing-read "Open request: " choices nil t) choices))
      (cdar choices))))

(defun agent-review-open-request ()
  "Visit a waiting agent in its live terminal."
  (interactive)
  (agent-review-attach (agent-review--pick-request)))

(defun agent-review--blocked-agent (pane)
  (let ((agent (alist-get 'agent (agent-review--result "agent" "get" pane))))
    (unless (and (equal pane (alist-get 'pane_id agent))
                 (equal "blocked" (alist-get 'agent_status agent)))
      (user-error "Herdr no longer reports a request in %s" pane))
    agent))

(defun agent-review--request-token (agent)
  (mapcar (lambda (field) (alist-get field agent))
          '(pane_id terminal_id agent agent_session state_change_seq)))

(defun agent-review--visible (pane)
  (agent-review--cli "agent" "read" pane "--source" "visible" "--format" "text"))

(defun agent-review--codex-status-id (screen)
  "Read the Session field of the last visible Codex /status card in SCREEN."
  (with-temp-buffer
    (insert screen)
    (goto-char (point-max))
    (when (re-search-backward "^[[:blank:]]*>_ OpenAI Codex (v[0-9]" nil t)
      (let ((limit (save-excursion (or (re-search-forward "^›" nil t) (point-max)))))
        (when (re-search-forward
               (concat "^[[:blank:]]*Session:[[:blank:]]+"
                       "\\([[:xdigit:]]\\{8\\}\\(?:-[[:xdigit:]]\\{4\\}\\)\\{3\\}-[[:xdigit:]]\\{12\\}\\)"
                       "[[:blank:]]*$") limit t)
          (match-string-no-properties 1))))))

;;;###autoload
(defun agent-review-link-codex-session ()
  "Link this pane to the exact ID shown by Codex's /status command."
  (interactive)
  (let* ((pane (or agent-review--pane-id (user-error "Open the parent Codex pane from Treemacs")))
         (agent (alist-get 'agent (agent-review--result "agent" "get" pane)))
         (existing (alist-get 'agent_session agent)))
    (unless (and (equal pane (alist-get 'pane_id agent)) (equal "codex" (alist-get 'agent agent)))
      (user-error "Select a live Codex pane"))
    (if existing
        (message "Herdr already has a session identity for %s" pane)
      (let ((id (or (agent-review--codex-status-id (agent-review--visible pane))
                    (user-error "Run /status in this Codex pane so its Session field is visible"))))
        (agent-review--cli "pane" "report-agent-session" pane "--source" "herdr:codex"
                           "--agent" "codex" "--seq"
                           (number-to-string (car (time-convert nil 1000000000)))
                           "--agent-session-id" id)
        (let* ((updated (alist-get 'agent (agent-review--result "agent" "get" pane)))
               (ref (alist-get 'agent_session updated)))
          (unless (and (equal pane (alist-get 'pane_id updated))
                       (equal "id" (alist-get 'kind ref)) (equal id (alist-get 'value ref)))
            (user-error "Herdr did not confirm the session identity for %s" pane)))
        (message "Linked %s. New review side chats can fork this Codex session" pane)))))

(defun agent-review--respond (pane token screen paste)
  (let ((input
         (if paste
             (read-string "Text to insert into the displayed request: ")
           (let ((key (read-key "Key for this request (letter, digit, arrow, RET or ESC; C-g cancels): ")))
             (pcase key
               ((or 13 'return) "enter") ((or 27 'escape) "esc")
               ((or 'up 'down 'left 'right) (symbol-name key))
               (32 "space")
               ((and (pred integerp) (guard (<= 33 key 126))) (char-to-string key))
               (_ (user-error "Unsupported key")))))))
    (when (string-empty-p input) (user-error "Empty answer"))
    (unless (and (equal screen (agent-review--visible pane))
                 (equal token (agent-review--request-token (agent-review--blocked-agent pane))))
      (user-error "The request changed. Refresh it before answering"))
    (if paste
        (agent-review--cli "pane" "send-text" pane input)
      (agent-review--cli "agent" "send-keys" pane input))
    (message "Sent to %s. Refresh to see its current response" pane)))

(defun agent-review-answer-request (pane)
  "Read a Herdr question or approval and answer it from Emacs Help."
  (interactive (list (if (and (derived-mode-p 'agent-review-agents-mode)
                              (tabulated-list-get-id))
                         (tabulated-list-get-id)
                       (agent-review--pick-request))))
  (let* ((agent (agent-review--blocked-agent pane))
         (token (agent-review--request-token agent))
         (screen (agent-review--visible pane))
         (help-window-select t))
    (when (string-blank-p screen) (user-error "Herdr returned an empty request screen"))
    (with-help-window (help-buffer)
      (with-current-buffer standard-output
        (insert (format "Herdr request from %s (%s)\n\n"
                        (or (alist-get 'name agent) (alist-get 'agent agent) pane) pane))
        (dolist (action '(("Send key…" . key) ("Insert text…" . paste)
                          ("Refresh" . refresh) ("Open terminal" . attach)))
          (let ((kind (cdr action)))
            (insert-text-button (car action) 'follow-link t
                                'action (lambda (_button)
                                          (pcase kind
                                            ('refresh (agent-review-answer-request pane))
                                            ('attach (agent-review-attach pane))
                                            (_ (agent-review--respond pane token screen
                                                                      (eq kind 'paste)))))))
          (insert "   "))
        (insert "\n\n" screen)))))

(defvar agent-review--waiting nil)

(defun agent-review--notify-states (agents &optional snapshot)
  (let ((rows (agent-review--remember (agent-review--format-entries agents snapshot))))
    (let (current new)
      (dolist (agent agents)
        (when (equal "blocked" (alist-get 'agent_status agent))
          (let ((token (agent-review--request-token agent)))
            (push token current)
            (unless (member token agent-review--waiting)
              (push (aref (cadr (assoc (alist-get 'pane_id agent) rows)) 0) new)))))
      (setq agent-review--waiting current)
      (when new
        (message "Herdr needs input from %s. %s" (string-join (nreverse new) ", ")
                 (substitute-command-keys "\\[agent-review-answer-request] to answer"))))
    (when (fboundp 'agent-review-tree--refresh)
      (agent-review-tree--refresh rows))))

(defun agent-review--disconnected ()
  (setq agent-review--offline t agent-review--roster nil)
  (when (fboundp 'agent-review-tree--refresh)
    (agent-review-tree--refresh nil)))

(defun agent-review--read-notification-snapshot ()
  "Refresh the roster from the Herdr response in the current buffer."
  (goto-char (point-min))
  (condition-case nil
      (let* ((response (json-parse-buffer :object-type 'alist :array-type 'list :null-object nil))
             (snapshot (agent-review--snapshot response))
             (agents (assq 'agents snapshot)))
        (if agents
            (agent-review--notify-states (cdr agents) snapshot)
          (agent-review--disconnected)))
    (json-error (agent-review--disconnected))))

(defun agent-review--notification-finished (proc _event)
  (when (memq (process-status proc) '(exit signal))
    (let ((buffer (process-buffer proc)))
      (unwind-protect
          (when (eq proc agent-review--notification-process)
            (if (and (eq (process-status proc) 'exit)
                     (zerop (process-exit-status proc))
                     (buffer-live-p buffer))
                (with-current-buffer buffer (agent-review--read-notification-snapshot))
              (agent-review--disconnected)))
        (when-let* ((timer (process-get proc 'agent-review-timeout)))
          (cancel-timer timer))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(defun agent-review--notification-poll ()
  (unless (process-live-p agent-review--notification-process)
    (let ((default-directory temporary-file-directory)
          (buffer (generate-new-buffer " *Herdr notification poll*")))
      (condition-case nil
          (let ((proc (make-process :name "Herdr notifications" :buffer buffer :noquery t
                                    :command (list agent-review-herdr-program "api" "snapshot")
                                    :connection-type 'pipe :coding 'utf-8-unix
                                    :sentinel #'agent-review--notification-finished)))
            (setq agent-review--notification-process proc)
            (process-put proc 'agent-review-timeout
                         (run-at-time 8 nil (lambda ()
                                              (when (process-live-p proc) (delete-process proc))))))
        (file-error (kill-buffer buffer) (agent-review--disconnected))))))

(define-minor-mode agent-review-notifications-mode
  "Keep agent activity up to date in Treemacs."
  :global t :group 'applications
  (when (timerp agent-review--notification-timer)
    (cancel-timer agent-review--notification-timer))
  (setq agent-review--notification-timer nil)
  (if agent-review-notifications-mode
      (setq agent-review--notification-timer
            (run-at-time 0 3 #'agent-review--notification-poll))
    (when (process-live-p agent-review--notification-process)
      (let ((proc agent-review--notification-process))
        (setq agent-review--notification-process nil)
        (delete-process proc)))
    (force-mode-line-update t)))

(unless (or noninteractive agent-review-notifications-mode)
  (agent-review-notifications-mode 1))

(provide 'agent-review)
;;; agent-review.el ends here
