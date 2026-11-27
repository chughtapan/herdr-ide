;;; agent-review-links.el --- Open links from attached agent panes -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'seq)
(require 'json)
(require 'subr-x)
(require 'url-util)
(require 'thingatpt)

(defvar agent-review--pane-id)
(declare-function agent-review--result "agent-review" (&rest args))
(declare-function agent-review--snapshot "agent-review" (response))
(declare-function agent-review--cli "agent-review" (&rest args))

(defun agent-review-links--markdown (text)
  (let ((start 0) links)
    (while (string-match "\\[\\([^]\n]+\\)\\](\\(?:<\\([^>\n]+\\)>\\|\\([^()\n]+\\)\\))" text start)
      (push (cons (match-string 1 text) (or (match-string 2 text) (match-string 3 text))) links)
      (setq start (match-end 0)))
    (nreverse links)))

(defun agent-review-links--terminal (text)
  (let ((start 0) links)
    (while (string-match "\e]8;[^;\a\e]*;\\([^\a\e]+\\)\\(?:\a\\|\e\\\\\\)\\(.*?\\)\e]8;[^;\a\e]*;\\(?:\a\\|\e\\\\\\)" text start)
      (let ((url (match-string 1 text)) (label (match-string 2 text)))
        (setq start (match-end 0))
        (push (cons (replace-regexp-in-string "\e\\[[0-?]*[ -/]*[@-~]" "" label) url) links)))
    (nreverse links)))

(defvar-local agent-review-links--session-file nil)

(defun agent-review-links--transcript (agent)
  (let* ((ref (alist-get 'agent_session agent)) (id (alist-get 'value ref))
         (root (expand-file-name "sessions/" (or (getenv "CODEX_HOME") "~/.codex"))))
    (when (and (equal "codex" (or (alist-get 'agent ref) (alist-get 'agent agent)))
               (stringp id))
      (cond ((and (equal (alist-get 'kind ref) "path") (file-name-absolute-p id)
                  (not (file-remote-p id)) (file-readable-p id)) id)
            ((and (equal (alist-get 'kind ref) "id")
                  (string-match-p "\\`[a-fA-F0-9-]+\\'" id))
             (unless (equal id (car agent-review-links--session-file))
               (when-let* ((path (car (file-expand-wildcards
                                       (concat root "????/??/??/*-" id ".jsonl")))))
                 (setq agent-review-links--session-file (cons id path))))
             (and (equal id (car agent-review-links--session-file))
                  (cdr agent-review-links--session-file)))))))

(defun agent-review-links--recent-markdown (file)
  ;; Read complete assistant records from the recent tail of this pane's own session.
  (with-temp-buffer
    (let* ((size (file-attribute-size (file-attributes file)))
           (offset (max 0 (- size (* 2 1024 1024))))
           (coding-system-for-read 'utf-8-unix) links)
      (insert-file-contents file nil offset)
      (goto-char (point-max))
      (while (and (> (point) (point-min)) (zerop (forward-line -1)))
        (when (and (or (zerop offset) (> (point) (point-min)))
                   (save-excursion (search-forward "](" (line-end-position) t)))
          (let* ((obj (ignore-errors (json-parse-string
                                      (buffer-substring-no-properties (point) (line-end-position))
                                      :object-type 'alist :array-type 'list)))
                 (msg (alist-get 'payload obj)))
            (when (and (equal (alist-get 'type obj) "response_item")
                       (equal (alist-get 'role msg) "assistant"))
              (dolist (part (alist-get 'content msg))
                (when-let* ((text (alist-get 'text part)))
                  (setq links (nconc links (agent-review-links--markdown text)))))))))
      links)))

(defvar-local agent-review-links--file-cache nil)

(defun agent-review-links--file-targets (file)
  (let* ((attrs (file-attributes file))
         (stamp (list (file-attribute-size attrs) (file-attribute-modification-time attrs)))
         (entry (assoc file agent-review-links--file-cache)))
    (if (equal stamp (cadr entry)) (cddr entry)
      (let ((links (agent-review-links--recent-markdown file)))
        (setq agent-review-links--file-cache
              (seq-take (cons (cons file (cons stamp links))
                              (assoc-delete-all file agent-review-links--file-cache)) 8))
        links))))

(defun agent-review-links--index-files (directory)
  "Return recent local Codex transcripts recorded for DIRECTORY."
  (let ((db (expand-file-name "state_5.sqlite" (or (getenv "CODEX_HOME") "~/.codex"))))
    (when (and (executable-find "sqlite3") (file-readable-p db)
               directory (not (file-remote-p directory)))
      (with-temp-buffer
        (let ((query (format "SELECT rollout_path FROM threads WHERE cwd='%s' ORDER BY updated_at DESC LIMIT 6"
                             (replace-regexp-in-string "'" "''" (directory-file-name directory) t t))))
          (when (zerop (call-process "sqlite3" nil t nil "-readonly" "-json" db query))
            (goto-char (point-min))
            (unless (eobp)
              (mapcar (lambda (row) (alist-get 'rollout_path row))
                      (json-parse-buffer :object-type 'alist :array-type 'list)))))))))

(defun agent-review-links--visible-text (text)
  (replace-regexp-in-string "[[:space:]]+" " " text))

(defun agent-review-links--screen-targets (screen)
  (let ((urls nil) (start 0))
    (while (string-match "https?://[^[:space:]<>()\\\"]+" screen start)
      (push (cons (match-string 0 screen) (match-string 0 screen)) urls)
      (setq start (match-end 0)))
    (append (agent-review-links--markdown screen) (nreverse urls))))

(defun agent-review-links--agent ()
  "Return the attached agent or the focused agent in the full console."
  (if agent-review--pane-id
      (alist-get 'agent (ignore-errors
                          (agent-review--result "agent" "get" agent-review--pane-id)))
    (let* ((snapshot (ignore-errors (agent-review--snapshot (agent-review--result "api" "snapshot"))))
           (pane (alist-get 'focused_pane_id snapshot)))
      (seq-find (lambda (row) (equal pane (alist-get 'pane_id row)))
                (append (alist-get 'agents snapshot) (alist-get 'panes snapshot))))))

(defun agent-review-links--targets (agent directory)
  (let* ((text (buffer-substring-no-properties (point-min) (point-max)))
         (normalized (agent-review-links--visible-text text))
         (pane (or (alist-get 'pane_id agent) agent-review--pane-id))
         (screen (and pane (ignore-errors
                             (agent-review--cli "agent" "read" pane
                                                "--source" "visible" "--format" "ansi"))))
         (file (agent-review-links--transcript agent))
         (links (append (and screen (agent-review-links--terminal screen))
                        (agent-review-links--screen-targets text))))
    (cond
     ((and file (file-readable-p file))
      (setq links (append links (agent-review-links--file-targets file))))
     ((and (equal "codex" (alist-get 'agent agent))
           (null (alist-get 'agent_session agent)))
      ;; Without an identity, match only labels visible in this Codex pane.
      (dolist (path (agent-review-links--index-files directory))
        (when (and (stringp path) (not (file-remote-p path)) (file-readable-p path))
          (dolist (entry (agent-review-links--file-targets path))
            (when (and (not (string-empty-p (car entry)))
                       (string-search (agent-review-links--visible-text (car entry)) normalized))
              (push entry links)))))))
    (delete-dups links)))

(defun agent-review-links--hit-p (label)
  (let ((pos (point))
        (words (split-string label "[[:space:]]+" t)))
    (when words
      (save-excursion
        (let ((end (line-end-position 4))
              (pattern (mapconcat #'regexp-quote words "[[:space:]]+")))
          (goto-char (line-beginning-position -2))
          (catch 'hit
            (while (re-search-forward pattern end t)
              (when (and (<= (match-beginning 0) pos) (< pos (match-end 0)))
                (throw 'hit t)))))))))

(defun agent-review-links--visit (target directory)
  (cond
   ((string-match-p "\\`https?://" target) (eww target))
   (t
    (when (string-prefix-p "file://" target)
      (unless (string-match "\\`file://\\(?:localhost\\)?\\(/.*\\)\\'" target)
        (user-error "The link points to another machine"))
      (setq target (decode-coding-string (url-unhex-string (match-string 1 target)) 'utf-8)))
    (when (or (file-remote-p target) (string-match-p "\\`[[:alpha:]][[:alnum:]+.-]*://" target))
      (user-error "Unsupported link target"))
    (let (line column)
      (when (string-match "\\(?:#L\\([0-9]+\\)\\(?:C\\([0-9]+\\)\\)?\\|:\\([0-9]+\\)\\(?::\\([0-9]+\\)\\)?\\)\\'" target)
        (setq line (string-to-number (or (match-string 1 target) (match-string 3 target)))
              column (or (match-string 2 target) (match-string 4 target))
              target (substring target 0 (match-beginning 0))))
      (unless (or directory (file-name-absolute-p target))
        (user-error "Herdr could not identify the directory for this relative link"))
      (let ((path (expand-file-name target directory)))
        (unless (file-exists-p path) (user-error "File no longer exists: %s" path))
        (find-file-other-window path)
        (when line
          (goto-char (point-min))
          (forward-line (1- line))
          (when column (move-to-column (max 0 (1- (string-to-number column)))))))))))

(defun agent-review-open-link (&optional mouse)
  "Visit the link at point, or choose a link from this agent."
  (interactive)
  (unless (or agent-review--pane-id (equal (buffer-name) "*Herdr console*"))
    (user-error "Open a Herdr agent terminal or console"))
  (let* ((agent (agent-review-links--agent))
         (directory (or (alist-get 'foreground_cwd agent) (alist-get 'cwd agent)
                        (and agent-review--pane-id default-directory)))
         (targets (save-excursion (agent-review-links--targets agent directory)))
         (hits (seq-filter (lambda (pair) (or (agent-review-links--hit-p (car pair))
                                               (agent-review-links--hit-p (cdr pair)))) targets))
         (literal (thing-at-point 'url t))
         (choices (or hits (unless mouse targets))))
    (let ((target
           (cond ((and hits (null (cdr hits))) (cdar hits))
                 ((and (null hits) literal (string-match-p "\\`https?://" literal)) literal)
                 (choices
                  (let ((items (mapcar (lambda (pair)
                                         (cons (format "%s  —  %s" (car pair) (cdr pair))
                                               (cdr pair))) choices)))
                    (cdr (assoc (completing-read "Open agent link: " items nil t) items))))
                 ((not mouse) (user-error "No link destination found in this terminal or session")))))
      (when target
        (agent-review-links--visit target directory)
        t))))

(declare-function vterm-copy-mode "vterm" (&optional arg))

(defun agent-review-links--bottom-cell (window)
  "Return the one-based terminal cell for a Back to bottom label under point."
  (save-excursion
    (let ((clicked (point)) (end (line-end-position)) (case-fold-search t))
      (beginning-of-line)
      (when (and (re-search-forward "\\(?:[↓⬇▼][[:blank:]]*\\)?\\b\\(back to bottom\\)\\b" end t)
                 (<= (match-beginning 0) clicked) (<= clicked (match-end 0)))
        ;; Use the actual terminal grid. Font metrics, fringes and text scale
        ;; can put a nominal mouse coordinate on the row above the control.
        (goto-char (+ (match-beginning 1) 5))
        (let* ((proc (get-buffer-process (current-buffer)))
               (height (or (and proc (process-get proc 'agent-review-rows))
                           (window-body-height window)))
               (col (1+ (current-column)))
               (row (1+ (- height (count-lines (line-beginning-position) (point-max))))))
          (when (<= 1 row height) (cons col row)))))))

(defun agent-review-links--send-click (cell shift)
  (when-let* ((proc (get-buffer-process (current-buffer))) ((process-live-p proc)))
    (let ((coords (format "%d;%d;%d" (if shift 4 0) (car cell) (cdr cell))))
      (process-send-string proc (concat "\e[<" coords "M\e[<" coords "m")))))

(defun agent-review-mouse-open-link (event)
  "Activate a terminal control or open the link beneath EVENT."
  (interactive "e")
  (let* ((pos (event-end event))
         (window (posn-window pos))
         (cell (posn-col-row pos t))
         (shift (memq 'shift (event-modifiers event))))
    (mouse-set-point event)
    (let ((bottom (agent-review-links--bottom-cell window)))
      (cond
       (bottom
        (when (bound-and-true-p vterm-copy-mode) (vterm-copy-mode -1))
        (agent-review-links--send-click bottom nil))
       ((agent-review-open-link t))
       ((not (bound-and-true-p vterm-copy-mode))
        (agent-review-links--send-click
         (cons (1+ (max 0 (car cell))) (1+ (max 0 (cdr cell)))) shift))))))

(provide 'agent-review-links)
;;; agent-review-links.el ends here
