;;; herdr-ide.el --- Connect Emacs to running Herdr agents -*- lexical-binding: t; -*-

;; Version: 0.2.0
;; Package-Requires: ((emacs "29.1") (treemacs "0") (vterm "0") (magit "0") (websocket "1.12") (transient "0.9.0"))
;; Keywords: tools, processes
;; URL: https://github.com/chughtapan/herdr-ide

;;; Commentary:
;; Open existing Herdr panes from Treemacs and ask about source or Magit hunks
;; in background side chats. Connected Claude panes use claude-code-ide.

;;; Code:

;;;###autoload (autoload 'herdr-ide-ask "herdr-ide" nil t)
;;;###autoload (autoload 'herdr-ide-propose "herdr-ide" nil t)
;;;###autoload (autoload 'herdr-ide-read-reply "herdr-ide" nil t)
;;;###autoload (autoload 'herdr-ide-side-chats "herdr-ide" nil t)
;;;###autoload (unless noninteractive (if after-init-time (require 'herdr-ide) (add-hook 'after-init-hook (lambda () (require 'herdr-ide)))))
;;;###autoload (with-eval-after-load 'treemacs (require 'herdr-ide))

(require 'subr-x)
(require 'json)
(require 'seq)
(require 'cl-lib)
(require 'help-mode)
(require 'vc-git)

(declare-function magit-current-file "magit-git" ())

(let ((vendor (expand-file-name "lisp"
                                (file-name-directory (or load-file-name buffer-file-name)))))
  (when (file-directory-p vendor)
    (add-to-list 'load-path vendor)))

;;;; Source selections

(defun herdr-ide--root (&optional directory)
  "Return the Git worktree or the ordinary directory containing the file."
  (let ((dir (or directory (and buffer-file-name (file-name-directory buffer-file-name))
                 default-directory)))
    (file-name-as-directory (file-truename (or (vc-git-root dir) dir)))))

(defun herdr-ide--anchor (beg end root)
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

(declare-function vterm "vterm" (&optional arg))
(defvar vterm-shell)
(defvar vterm-min-window-width)
(defvar vterm-buffer-name-string)
(defvar vterm-kill-buffer-on-exit)
(defgroup herdr-ide nil
  "Work with running Herdr agents from Emacs."
  :group 'tools)

(defcustom herdr-ide-default-agent "codex"
  "Herdr agent kind used by `herdr-ide-start'."
  :type 'string :group 'herdr-ide)

(defcustom herdr-ide-herdr-program
  (or (executable-find "herdr")
      (let ((local (expand-file-name "~/.local/bin/herdr")))
        (and (file-executable-p local) local))
      "herdr")
  "Classic Herdr executable used to inspect and attach to agents."
  :type 'string :group 'herdr-ide)

;;;; Herdr transport and agent roster

(defun herdr-ide--cli (&rest args)
  (with-temp-buffer
    (let ((status (apply #'process-file herdr-ide-herdr-program nil
                         (list t t) nil args)))
      (unless (equal status 0)
        (user-error "Herdr: %s" (string-trim (buffer-string))))
      (buffer-string))))

(defun herdr-ide--result (&rest args)
  (alist-get 'result (json-parse-string (apply #'herdr-ide--cli args)
                                        :object-type 'alist :array-type 'list
                                        :null-object nil)))

(defvar-local herdr-ide--pane-id nil
  "ID of the Herdr pane attached to this terminal buffer.")
(defvar herdr-ide--roster nil
  "Latest agent rows, keyed by pane ID, from a successful snapshot.")
(defvar herdr-ide--offline nil
  "Non-nil if the most recent snapshot failed.")

(defun herdr-ide--snapshot (response)
  "Extract the session snapshot from Herdr CLI RESPONSE."
  (let ((result (or (alist-get 'result response) response)))
    (or (alist-get 'snapshot result) result)))

(defun herdr-ide--location-label (id records key fallback)
  (let ((record (seq-find (lambda (item) (equal id (alist-get key item))) records)))
    (or (alist-get 'label record)
        (and (alist-get 'number record) (format "%s %s" fallback (alist-get 'number record)))
        id "")))

(defun herdr-ide--format-entries (agents &optional snapshot)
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
                               (herdr-ide--location-label (alist-get 'workspace_id agent)
                                                             (alist-get 'workspaces snapshot)
                                                             'workspace_id "Space")
                               (herdr-ide--location-label (alist-get 'tab_id agent)
                                                             (alist-get 'tabs snapshot)
                                                             'tab_id "Tab")))))
          agents))

(defun herdr-ide--buffer-label (row)
  (format "*Herdr: %s*" (aref (cadr row) 0)))

(defun herdr-ide--row-directory (row)
  (when-let* ((fields (cadr row))
              (dir (aref fields 4))
              ((file-name-absolute-p dir))
              ((not (file-remote-p dir)))
              ((file-directory-p dir)))
    (file-name-as-directory (expand-file-name dir))))

(defun herdr-ide--remember (rows)
  (setq herdr-ide--offline nil herdr-ide--roster rows)
  (dolist (buffer (buffer-list))
    (when-let* ((id (buffer-local-value 'herdr-ide--pane-id buffer))
                (row (assoc id rows)))
      (with-current-buffer buffer
        (when-let* ((dir (herdr-ide--row-directory row)))
          (setq default-directory dir))
        (let ((label (herdr-ide--buffer-label row)))
          (unless (or (equal (buffer-name) label) (get-buffer label))
            (rename-buffer label))))))
  rows)

(defun herdr-ide--entries ()
  (let ((snapshot (herdr-ide--snapshot (herdr-ide--result "api" "snapshot"))))
    (herdr-ide--remember (herdr-ide--format-entries (alist-get 'agents snapshot) snapshot))))

(defun herdr-ide--pick ()
  (let ((choices (mapcar (lambda (row)
                           (cons (string-join (append (cadr row) nil) "  ")
                                 (car row)))
                         (herdr-ide--entries))))
    (unless choices (user-error "No agents yet.  Run M-x herdr-ide-start"))
    (cdr (assoc (completing-read "Herdr agent: " choices nil t) choices))))

;;;; Review routing

(defvar herdr-ide--review-panes (make-hash-table :test #'equal)
  "Most recently opened Herdr review pane per worktree.")

(defun herdr-ide--pane-root (row)
  (when-let* ((dir (herdr-ide--row-directory row)))
    (herdr-ide--root dir)))

(defun herdr-ide--remember-review-pane (row)
  (when-let* ((root (herdr-ide--pane-root row)))
    (puthash root (car row) herdr-ide--review-panes)))

(defun herdr-ide--review-recipient (directory choose)
  "Choose a parent agent for DIRECTORY, reusing the last choice unless CHOOSE."
  (let* ((parents (seq-remove #'herdr-ide-side--parent (herdr-ide--entries)))
         (by-root (seq-group-by #'herdr-ide--pane-root parents))
         ;; A Git checkout owns its files. Outside Git, the nearest agent
         ;; directory wins, so an agent in a subdirectory can handle its files.
         (root (if (vc-git-root directory) directory
                 (car (sort (seq-filter (lambda (dir) (and dir (string-prefix-p dir directory)))
                                        (mapcar #'car by-root))
                            (lambda (a b) (> (length a) (length b)))))))
         (rows (and root (cdr (assoc root by-root))))
         (last (assoc (gethash root herdr-ide--review-panes) rows)))
    (cond
     ((null rows)
      (user-error "No live Herdr agent for %s. Start one here with M-x herdr-ide-start" directory))
     ((and last (not choose)) last)
     ((null (cdr rows)) (car rows))
     (t
      (let ((choices (mapcar (lambda (row)
                               (let ((fields (cadr row)))
                                 (cons (format "%s (%s, %s)" (aref fields 0)
                                               (aref fields 1) (car row))
                                       row)))
                             rows)))
        (cdr (assoc (completing-read "Review agent: " choices nil t) choices)))))))

(load (expand-file-name "herdr-ide-thread.el"
                        (file-name-directory (or load-file-name buffer-file-name))) nil t)

(load (expand-file-name "herdr-ide-side.el"
                        (file-name-directory (or load-file-name buffer-file-name))) nil t)

(defun herdr-ide--prompt (pane text)
  (when (string-blank-p text) (user-error "Enter a task or question"))
  (herdr-ide--cli "agent" "prompt" pane text)
  (message "Herdr accepted the prompt for %s" pane))

;;;; Terminal attachments

(defun herdr-ide--adjust-terminal-size (proc windows)
  "Remember the dimensions vterm actually assigns to PROC."
  (let ((size (funcall (process-get proc 'herdr-ide-size-handler) proc windows)))
    (when size (process-put proc 'herdr-ide-rows (cdr size)))
    size))

(defun herdr-ide--fit-terminal ()
  "Synchronize the Herdr PTY with the terminal window after hiding its mode line."
  (when-let* ((proc (get-buffer-process (current-buffer)))
              ((process-live-p proc))
              (handler (process-get proc 'adjust-window-size-function)))
    (unless (eq handler #'herdr-ide--adjust-terminal-size)
      (process-put proc 'herdr-ide-size-handler handler)
      (process-put proc 'adjust-window-size-function #'herdr-ide--adjust-terminal-size))
    (when-let* ((windows (get-buffer-window-list (current-buffer) nil t))
                (size (herdr-ide--adjust-terminal-size proc windows)))
      (set-process-window-size proc (cdr size) (car size)))))

(defun herdr-ide--terminal (name directory &rest args)
  "Display a live Herdr client in NAME, starting in DIRECTORY with ARGS."
  (require 'vterm)
  (let* ((attached (equal (car args) "agent"))
         (buffer (get-buffer name)))
    (when attached (require 'claude-code-ide))
    (unless (and buffer (get-buffer-process buffer)
                 (process-live-p (get-buffer-process buffer)))
      (when buffer (kill-buffer buffer))
      (let ((default-directory (or directory default-directory))
            (vterm-shell (mapconcat #'shell-quote-argument
                                    (cons herdr-ide-herdr-program args) " "))
            (vterm-kill-buffer-on-exit nil)
            (vterm-min-window-width 1))
        ;; vterm initially displays in the selected window. Restore the layout
        ;; before placing an attached agent in the upstream IDE panel.
        (setq buffer (if attached (save-window-excursion (vterm name)) (vterm name)))
        (with-current-buffer buffer
          (setq-local mode-line-format nil
                      vterm-min-window-width 1
                      scroll-margin 0
                      hscroll-margin 0
                      line-spacing 0
                      vterm-buffer-name-string nil
                      vterm-kill-buffer-on-exit nil))))
    (if attached
        (claude-code-ide--display-buffer-in-side-window buffer)
      (pop-to-buffer buffer))
    (with-current-buffer buffer (herdr-ide--fit-terminal))
    buffer))

(defun herdr-ide-console ()
  "Open the full Herdr TUI with its workspace sidebar and pane layout."
  (interactive)
  (let ((buffer (herdr-ide--terminal "*Herdr console*" default-directory)))
    (with-current-buffer buffer (herdr-ide-pane-mode 1))
    buffer))

(defun herdr-ide--wheel (event)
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

(load (expand-file-name "herdr-ide-links.el"
                        (file-name-directory (or load-file-name buffer-file-name))) nil t)
(declare-function herdr-ide-open-link "herdr-ide-links" (&optional mouse))
(declare-function herdr-ide-mouse-open-link "herdr-ide-links" (event))
(declare-function vterm-send-key "vterm" (key &optional shift meta ctrl accept-proc-output))
(defun herdr-ide-send-shift-left ()
  "Send Shift+Left to the live Herdr terminal."
  (interactive)
  (if (bound-and-true-p vterm-copy-mode)
      (let ((this-command-keys-shift-translated t)) (call-interactively #'left-char))
    (vterm-send-key "<left>" t)))

(defvar herdr-ide-pane-mode-map (make-sparse-keymap))
(keymap-set herdr-ide-pane-mode-map "S-<left>" #'herdr-ide-send-shift-left)
(keymap-set herdr-ide-pane-mode-map "C-x C-o" #'herdr-ide-open-link)
(keymap-set herdr-ide-pane-mode-map "<mouse-1>" #'herdr-ide-mouse-open-link)
(keymap-set herdr-ide-pane-mode-map "S-<down-mouse-1>" #'ignore)
(keymap-set herdr-ide-pane-mode-map "S-<mouse-1>" #'herdr-ide-mouse-open-link)
;; Also remove the old Page Up override from already-loaded keymaps.
(keymap-unset herdr-ide-pane-mode-map "<prior>" t)
(dolist (key '("<wheel-up>" "<wheel-down>" "<mouse-4>" "<mouse-5>"))
  (keymap-set herdr-ide-pane-mode-map key #'herdr-ide--wheel))

(define-minor-mode herdr-ide-pane-mode
  "Forward wheel events to the attached Herdr terminal."
  :lighter nil :keymap herdr-ide-pane-mode-map)

(defvar-local herdr-ide--ide-session nil)

(defun herdr-ide-attach (pane)
  "Open Herdr's interactive attach client for PANE in an Emacs terminal."
  (interactive (list (herdr-ide--pick)))
  (let* ((row (assoc pane herdr-ide--roster))
         (existing (seq-find (lambda (buffer)
                               (equal pane (buffer-local-value 'herdr-ide--pane-id buffer)))
                             (buffer-list)))
         (name (if existing (buffer-name existing)
                 (generate-new-buffer-name
                  (if row (herdr-ide--buffer-label row) (format "*Herdr: %s*" pane)))))
         (dir (herdr-ide--row-directory row))
         (buffer (herdr-ide--terminal name dir "agent" "attach" pane)))
    (with-current-buffer buffer
      (setq herdr-ide--pane-id pane)
      (when dir (setq default-directory dir))
      (herdr-ide-pane-mode 1)
      (when (and dir (not herdr-ide--ide-session)
                 (not (herdr-ide-side--parent row))
                 (string-match-p "claude" (downcase (aref (cadr row) 1))))
        (condition-case err (herdr-ide--connect-ide row)
          (error (message "Claude terminal open. IDE connection: %s" (error-message-string err))))))
    (if-let* ((parent (herdr-ide-side--parent row)))
        (progn (puthash parent pane herdr-ide-side--selected)
               (herdr-ide--remember-review-pane (assoc parent herdr-ide--roster)))
      (herdr-ide--remember-review-pane row))
    buffer))

;;;; Optional Claude IDE connection

(declare-function claude-code-ide--get-working-directory "claude-code-ide" ())
(declare-function claude-code-ide-mcp-create-session "claude-code-ide-mcp")
(declare-function claude-code-ide-mcp--stop-session "claude-code-ide-mcp")
(declare-function claude-code-ide-mcp--sessions-for-project "claude-code-ide-mcp")
(declare-function claude-code-ide-mcp-session-port "claude-code-ide-mcp")

(defun herdr-ide-disconnect-ide ()
  "Close this attachment's Claude IDE endpoint.  Herdr owns the agent."
  (interactive)
  (when herdr-ide--ide-session
    (unwind-protect
        (claude-code-ide-mcp--stop-session herdr-ide--ide-session)
      (setq herdr-ide--ide-session nil))))

(defun herdr-ide-connect-ide ()
  "Offer an Emacs IDE endpoint to Claude in the current Herdr attachment."
  (interactive)
  (unless herdr-ide--pane-id
    (user-error "Open a Claude agent from Treemacs first"))
  (herdr-ide--connect-ide (assoc herdr-ide--pane-id (herdr-ide--entries))))

(defun herdr-ide--connect-ide (row)
  (let ((dir (herdr-ide--row-directory row)))
    (unless (and dir (string-match-p "claude" (downcase (aref (cadr row) 1))))
      (user-error "Select a live Claude pane with a local working directory"))
    (unless (and (require 'claude-code-ide nil t)
                 (fboundp 'claude-code-ide-mcp-create-session)
                 (fboundp 'claude-code-ide-mcp--stop-session))
      (user-error "Install manzaltu/claude-code-ide.el with per-instance MCP support"))
    ;; Use the same project identity as the upstream selection commands.
    (let* ((default-directory dir)
           (root (claude-code-ide--get-working-directory))
           (id (concat "herdr/" herdr-ide--pane-id))
           (sessions (claude-code-ide-mcp--sessions-for-project root)))
      (unless (memq herdr-ide--ide-session sessions)
        (herdr-ide-disconnect-ide))
      (unless herdr-ide--ide-session
        (when sessions
          (user-error "An Emacs Claude IDE endpoint already serves this checkout"))
        (setq herdr-ide--ide-session
              (claude-code-ide-mcp-create-session root id (aref (cadr row) 0)))
        (add-hook 'kill-buffer-hook #'herdr-ide-disconnect-ide nil t))
      (message "In this Claude pane, use /ide and select Emacs (port %s)"
               (claude-code-ide-mcp-session-port herdr-ide--ide-session)))))

;;;; Starting and managing agents

(defun herdr-ide--start-command (name kind pane &optional args)
  "Build the Herdr launch command for a parent or a fork."
  ;; Codex's SessionStart hook needs the launching pane's environment.
  (when (equal kind "codex")
    (setq args (cons "--no-daemon" args)))
  (append (list herdr-ide-herdr-program "agent" "start" name "--kind" kind "--pane" pane)
          (when args (cons "--" args))))

(defun herdr-ide--task-name (task pane)
  "Make a readable Herdr name from TASK, unique to the new PANE."
  (let* ((slug (replace-regexp-in-string "[^a-z0-9]+" "-" (downcase task)))
         (stem (string-trim (truncate-string-to-width slug 23) "-+" "-+")))
    (unless (string-match-p "\\`[a-z]" stem)
      (setq stem (truncate-string-to-width (concat "task-" stem) 23)))
    (concat (string-trim-right stem "-+") "-" (substring (secure-hash 'sha1 pane) 0 8))))

;;;###autoload
(defun herdr-ide-start (dir kind &optional name task)
  "Start KIND in DIR and open its terminal when ready.
With a prefix argument, choose the directory and provider.
Lisp callers may supply NAME and an initial TASK to send in the background."
  (interactive
   (if current-prefix-arg
       (list (read-directory-name "Directory: " default-directory nil t)
             (completing-read "Agent kind: " '("codex" "claude" "gemini" "opencode")
                              nil nil nil nil herdr-ide-default-agent))
     (list default-directory herdr-ide-default-agent)))
  (when (string-blank-p kind) (user-error "Choose an agent kind"))
  (when (and task (string-blank-p task)) (setq task nil))
  (when (file-remote-p dir)
    (user-error "Choose a local directory for Herdr"))
  (when (and name (not (let ((case-fold-search nil))
                         (string-match-p "\\`[a-z][a-z0-9_-]\\{0,31\\}\\'" name))))
    (user-error "Agent names must start with a lowercase letter and use at most 32 letters, digits, _ or -"))
  (let* ((workspace (herdr-ide--result "workspace" "create" "--cwd"
                                          (expand-file-name dir) "--no-focus"))
         (pane (alist-get 'pane_id (alist-get 'root_pane workspace))))
    (unless (stringp pane) (user-error "Herdr returned no root pane for the new workspace"))
    (let* ((name (or name (herdr-ide--task-name (or task kind) pane)))
           (log (generate-new-buffer (format "*Herdr start %s*" name))))
      (make-process
       :name "herdr-start" :buffer log :noquery t :connection-type 'pipe
       :command (herdr-ide--start-command name kind pane)
       :sentinel
       (lambda (proc _event)
         (when (memq (process-status proc) '(exit signal))
           (if (not (and (eq (process-status proc) 'exit) (zerop (process-exit-status proc))))
               (progn (display-buffer log)
                      (message "Start failed in %s.  See %s" pane (buffer-name log)))
             (kill-buffer log)
             (condition-case err
                 (if task (herdr-ide--prompt pane task)
                   (herdr-ide--entries)
                   (herdr-ide-attach pane))
               (error (message "%s started. Open it in Treemacs. %s"
                               name (error-message-string err))))))))
      (message "Starting %s in %s" name pane))))

(defconst herdr-ide--tree-file
  (expand-file-name "herdr-ide-treemacs.el"
                    (file-name-directory (or load-file-name buffer-file-name))))

(with-eval-after-load 'treemacs
  (load herdr-ide--tree-file nil t))

;; Apply the terminal layout to attachments opened with earlier versions.
(dolist (buffer (buffer-list))
  (with-current-buffer buffer
    (when (derived-mode-p 'vterm-mode)
      (when (string-match "\\`\\*Herdr pane \\([^ *]+\\)\\*\\'" (buffer-name))
        (setq herdr-ide--pane-id (match-string 1 (buffer-name))))
      (when (or herdr-ide--pane-id (equal (buffer-name) "*Herdr console*"))
        (setq-local mode-line-format nil)
        (herdr-ide--fit-terminal)
        (herdr-ide-pane-mode 1)))))

;;;; Attention requests and background updates

(defvar herdr-ide--notification-timer nil)
(defvar herdr-ide--notification-process nil)
(declare-function herdr-ide-tree--refresh "herdr-ide-treemacs" (rows))

(defun herdr-ide--pick-request ()
  "Visit a live agent that Herdr reports is waiting for input."
  (let* ((rows (seq-filter (lambda (row) (equal "blocked" (aref (cadr row) 2)))
                           (herdr-ide--entries)))
         (choices (mapcar (lambda (row)
                            (cons (format "%s (%s)" (aref (cadr row) 0) (car row))
                                  (car row)))
                          rows)))
    (unless choices (user-error "Herdr has no pending agent requests"))
    (if (cdr choices)
        (cdr (assoc (completing-read "Open request: " choices nil t) choices))
      (cdar choices))))

(defun herdr-ide-open-request ()
  "Visit a waiting agent in its live terminal."
  (interactive)
  (herdr-ide-attach (herdr-ide--pick-request)))

(defun herdr-ide--blocked-agent (pane)
  (let ((agent (alist-get 'agent (herdr-ide--result "agent" "get" pane))))
    (unless (and (equal pane (alist-get 'pane_id agent))
                 (equal "blocked" (alist-get 'agent_status agent)))
      (user-error "Herdr no longer reports a request in %s" pane))
    agent))

(defun herdr-ide--request-token (agent)
  (mapcar (lambda (field) (alist-get field agent))
          '(pane_id terminal_id agent agent_session state_change_seq)))

(defun herdr-ide--visible (pane)
  (herdr-ide--cli "agent" "read" pane "--source" "visible" "--format" "text"))

(defun herdr-ide--codex-status-id (screen)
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
(defun herdr-ide-link-codex-session ()
  "Link this pane to the exact ID shown by Codex's /status command."
  (interactive)
  (let* ((pane (or herdr-ide--pane-id (user-error "Open the parent Codex pane from Treemacs")))
         (agent (alist-get 'agent (herdr-ide--result "agent" "get" pane)))
         (existing (alist-get 'agent_session agent)))
    (unless (and (equal pane (alist-get 'pane_id agent)) (equal "codex" (alist-get 'agent agent)))
      (user-error "Select a live Codex pane"))
    (if existing
        (message "Herdr already has a session identity for %s" pane)
      (let ((id (or (herdr-ide--codex-status-id (herdr-ide--visible pane))
                    (user-error "Run /status in this Codex pane so its Session field is visible"))))
        (herdr-ide--cli "pane" "report-agent-session" pane "--source" "herdr:codex"
                           "--agent" "codex" "--seq"
                           (number-to-string (car (time-convert nil 1000000000)))
                           "--agent-session-id" id)
        (let* ((updated (alist-get 'agent (herdr-ide--result "agent" "get" pane)))
               (ref (alist-get 'agent_session updated)))
          (unless (and (equal pane (alist-get 'pane_id updated))
                       (equal "id" (alist-get 'kind ref)) (equal id (alist-get 'value ref)))
            (user-error "Herdr did not confirm the session identity for %s" pane)))
        (message "Linked %s. New review side chats can fork this Codex session" pane)))))

(defun herdr-ide--respond (pane token screen paste &optional choice)
  (let ((input
         (or choice
             (if paste
                 (read-string "Text to insert into the displayed request: ")
               (let ((key (read-key "Key for this request (letter, digit, arrow, RET or ESC; C-g cancels): ")))
                 (pcase key
                   ((or 13 'return) "enter") ((or 27 'escape) "esc")
                   ((or 'up 'down 'left 'right) (symbol-name key))
                   (32 "space")
                   ((and (pred integerp) (guard (<= 33 key 126))) (char-to-string key))
                   (_ (user-error "Unsupported key"))))))))
    (when (string-empty-p input) (user-error "Empty answer"))
    (unless (and (equal screen (herdr-ide--visible pane))
                 (equal token (herdr-ide--request-token (herdr-ide--blocked-agent pane))))
      (user-error "The request changed. Refresh it before answering"))
    (if paste
        (herdr-ide--cli "pane" "send-text" pane input)
      (herdr-ide--cli "agent" "send-keys" pane input))
    (message "Sent to %s. Refresh to see its current response" pane)))

(defun herdr-ide-answer-request (pane &optional background)
  "Read a Herdr question or approval and answer it from Emacs Help.
With BACKGROUND, display the request without moving keyboard focus."
  (interactive (list (herdr-ide--pick-request)))
  (let* ((agent (herdr-ide--blocked-agent pane))
         (token (herdr-ide--request-token agent))
         (screen (herdr-ide--visible pane))
         (help-window-select (not background))
         (display-buffer-overriding-action
          (if background
              '((display-buffer-reuse-window display-buffer-pop-up-window)
                (inhibit-same-window . t))
            display-buffer-overriding-action)))
    (when (string-blank-p screen) (user-error "Herdr returned an empty request screen"))
    (with-help-window (format "*Herdr request: %s*" pane)
      (with-current-buffer standard-output
        (insert (format "Herdr request from %s (%s)\n\n"
                        (or (alist-get 'name agent) (alist-get 'agent agent) pane) pane))
        (dolist (action '(("Send key…" . key) ("Insert text…" . paste)
                          ("Refresh" . refresh) ("Open terminal" . attach)))
          (let ((kind (cdr action)))
            (insert-text-button (car action) 'follow-link t
                                'action (lambda (_button)
                                          (pcase kind
                                            ('refresh (herdr-ide-answer-request pane))
                                            ('attach (herdr-ide-attach pane))
                                            (_ (herdr-ide--respond pane token screen
                                                                      (eq kind 'paste)))))))
          (insert "   "))
        (insert "\n\n" screen)
        ;; Only an explicitly focused request buffer accepts response keys.
        (let ((map (make-sparse-keymap)))
          (set-keymap-parent map (current-local-map))
          (dolist (key (string-to-list "0123456789yn"))
            (define-key map (vector key)
                        (lambda () (interactive)
                          (herdr-ide--respond pane token screen nil
                                              (char-to-string last-command-event)))))
          (use-local-map map))
        (insert "\n\nType a digit, y, or n here to send that choice.")))))

(defvar herdr-ide--waiting nil)

(defun herdr-ide--notify-states (agents &optional snapshot)
  (let ((rows (herdr-ide--remember (herdr-ide--format-entries agents snapshot))))
    (let (current)
      (dolist (agent agents)
        (when (equal "blocked" (alist-get 'agent_status agent))
          (let ((token (herdr-ide--request-token agent))
                (pane (alist-get 'pane_id agent)))
            (if (member token herdr-ide--waiting)
                (push token current)
              (condition-case err
                  (progn (herdr-ide-answer-request pane t)
                         (push token current))
                (error (message "Herdr request for %s: %s" pane (error-message-string err))))))))
      (setq herdr-ide--waiting current))
    (when (fboundp 'herdr-ide-tree--refresh)
      (herdr-ide-tree--refresh rows))))

(defun herdr-ide--disconnected ()
  (setq herdr-ide--offline t herdr-ide--roster nil)
  (when (fboundp 'herdr-ide-tree--refresh)
    (herdr-ide-tree--refresh nil)))

(defun herdr-ide--read-notification-snapshot ()
  "Refresh the roster from the Herdr response in the current buffer."
  (goto-char (point-min))
  (condition-case nil
      (let* ((response (json-parse-buffer :object-type 'alist :array-type 'list :null-object nil))
             (snapshot (herdr-ide--snapshot response))
             (agents (assq 'agents snapshot)))
        (if agents
            (herdr-ide--notify-states (cdr agents) snapshot)
          (herdr-ide--disconnected)))
    (json-error (herdr-ide--disconnected))))

(defun herdr-ide--notification-finished (proc _event)
  (when (memq (process-status proc) '(exit signal))
    (let ((buffer (process-buffer proc)))
      (unwind-protect
          (when (eq proc herdr-ide--notification-process)
            (if (and (eq (process-status proc) 'exit)
                     (zerop (process-exit-status proc))
                     (buffer-live-p buffer))
                (with-current-buffer buffer (herdr-ide--read-notification-snapshot))
              (herdr-ide--disconnected)))
        (when-let* ((timer (process-get proc 'herdr-ide-timeout)))
          (cancel-timer timer))
        (when (buffer-live-p buffer) (kill-buffer buffer))))))

(defun herdr-ide--notification-poll ()
  (unless (process-live-p herdr-ide--notification-process)
    (let ((default-directory temporary-file-directory)
          (buffer (generate-new-buffer " *Herdr notification poll*")))
      (condition-case nil
          (let ((proc (make-process :name "Herdr notifications" :buffer buffer :noquery t
                                    :command (list herdr-ide-herdr-program "api" "snapshot")
                                    :connection-type 'pipe :coding 'utf-8-unix
                                    :sentinel #'herdr-ide--notification-finished)))
            (setq herdr-ide--notification-process proc)
            (process-put proc 'herdr-ide-timeout
                         (run-at-time 8 nil (lambda ()
                                              (when (process-live-p proc) (delete-process proc))))))
        (file-error (kill-buffer buffer) (herdr-ide--disconnected))))))

(define-minor-mode herdr-ide-notifications-mode
  "Keep agent activity up to date in Treemacs."
  :global t :group 'herdr-ide
  (when (timerp herdr-ide--notification-timer)
    (cancel-timer herdr-ide--notification-timer))
  (setq herdr-ide--notification-timer nil)
  (if herdr-ide-notifications-mode
      (setq herdr-ide--notification-timer
            (run-at-time 0 3 #'herdr-ide--notification-poll))
    (when (process-live-p herdr-ide--notification-process)
      (let ((proc herdr-ide--notification-process))
        (setq herdr-ide--notification-process nil)
        (delete-process proc)))
    (force-mode-line-update t)))

(unless (or noninteractive herdr-ide-notifications-mode)
  (herdr-ide-notifications-mode 1))

(provide 'herdr-ide)
;;; herdr-ide.el ends here
