# Agent Review for Emacs

Keep your coding agents running in Herdr. From a source buffer or a Magit diff,
select a few lines and ask the agent about them. The reply appears beside the
selection. You can also request an edit, compare it in Ediff, and apply it to
your buffer when you’re ready.

## Install

You need Emacs 29.1 or later, classic Herdr running on the same machine, and
at least one agent in Herdr for your first review.

### With straight.el

Add this to `init.el` after your straight.el bootstrap, adjusting the checkout
path to match your machine:

```elisp
(straight-use-package
 '(agent-review
   :type nil
   :local-repo "~/dev/moltzap-wt/emacs-agent-review"
   :files ("agent-review*.el" "vendor/claude-code-ide/*.el"
           (:exclude "agent-review-tests.el" "agent-review-autoloads.el" "agent-review-pkg.el"))))
```

Restart Emacs and open `M-x treemacs`. Expand **Herdr agents** to see your
running agents. Straight builds the package from your checkout and loads its
autoloads at startup. Opening agent terminals requires vterm’s native module.

### With the built-in package manager

1. **Enable MELPA** if you haven’t already. Emacs uses its package archives
   to resolve Treemacs, vterm, Magit, websocket, and transient. Add this to
   your init file, evaluate it, and run `M-x package-refresh-contents` once:

   ```elisp
   (require 'package)
   (add-to-list 'package-archives '("melpa" . "https://melpa.org/packages/") t)
   ```

2. **Install the checkout directly in Emacs.** Run
   **`C-u M-x package-vc-install-from-checkout RET`**, choose the
   `emacs-agent-review/` directory, and enter **`agent-review`** at the
   package-name prompt. The prefix lets you specify the Lisp package name,
   which differs from the checkout’s directory name. Equivalently, while
   visiting this README, evaluate:

   ```elisp
   (package-vc-install-from-checkout default-directory "agent-review")
   ```

   Emacs links to this checkout and generates the autoloads. Keep the
   checkout in place. To open a live terminal, vterm also needs its native
   module. If vterm prompts to build it, follow its build instructions.

3. **Check the connection.** Open `M-x treemacs` and expand **Herdr agents**.
   You should see the same agents as in `herdr agent list`. If that command
   works in your shell but Emacs cannot find Herdr, set its path in your init:

   ```elisp
   (setq agent-review-herdr-program "/absolute/path/to/herdr")
   ```

## Ask your first question

Start an agent in Herdr as usual. Open a file in its working directory,
select a function, and run **`M-x agent-review-ask`**. Try “Why does this
function need the fallback?” With no active region, Ask sends the current line.
You can also select lines within a single Magit hunk.

Keep editing. When the answer arrives, click the inline reply. If you’ve
changed the selection or closed the buffer, run `M-x agent-review-read-reply`
in the same checkout to see the original excerpt and answer.

| What you want | What to do |
| --- | --- |
| Ask without interrupting the main conversation | `M-x agent-review-ask` opens or reuses a background side chat. |
| Choose a different agent | Use `C-u M-x agent-review-ask` or `C-u M-x agent-review-propose`. Opening an agent from Treemacs also selects it for that checkout. |
| Continue a side conversation | Open its reply and choose **Continue in side chat**. Use `M-x agent-review-side-chats` to switch chats or name a new topic. |
| Request an edit | `M-x agent-review-propose` sends the selection and a snapshot of the file, including unsaved edits, to the primary agent. |
| Review and apply an edit | Open the reply, choose **Compare in Ediff**, then quit Ediff with `q`. **Apply to buffer** makes one undoable edit. Save normally or choose **Decline**. |

Inside Git, routing uses the source file’s worktree. Outside Git, it uses the
nearest enclosing directory with a live agent. Agents in the same checkout
share the working tree and its diff. Before applying a proposal, Emacs checks
the buffer contents and the visited file’s modification time.

## Work with a running agent

In Treemacs, click an agent or press `RET` to open its Herdr terminal. The row
shows Herdr’s workspace, tab, agent name, and status. Hover for details.
**Open Herdr console** opens the full TUI. **Start agent…** is an optional
shortcut for launching an agent from Emacs.

- **Scroll** with the wheel or Page Up and Page Down. Click **Back to bottom**
  to follow live output. Use vterm’s `C-c C-t` for copy mode.
- **Open a link** with a click, Shift-click, or `C-x C-o`. Relative paths
  use the pane’s directory. Files open alongside the terminal, directories
  in Dired, and web links in EWW. Shift+Left goes to the live agent.
- **Answer a request** when Herdr marks an agent as blocked. Press `RET` on
  its row or run `M-x agent-review-answer-request`. Emacs Help shows the
  live request. **Send key…** sends a choice, **Insert text…** pastes text,
  and **Refresh** shows the result. If submission needs Enter, use
  **Send key…** and press `RET`. Emacs rechecks the screen before sending.
- **Toggle updates** with `M-x agent-review-notifications-mode`. By default
  Emacs polls every three seconds and announces new requests in the echo area.

### Side chats and session history

For Codex, Claude, and OpenCode, a tab labeled **fork** inherits the parent
conversation up to the fork. A **fresh** tab starts with the selected code
and question when the provider or its reported session ID cannot be forked.
Subsequent questions in that tab share its history. Herdr keeps the tabs
across Emacs restarts. Inline links and review history last for the current
Emacs session. To send Ask directly to the parent, set
`agent-review-questions-in-side-chats` to `nil`.

**Codex setup.** For automatic parent identification, enable the Herdr Codex
integration and start Codex in the Herdr pane with `codex --no-daemon`.
Emacs’s optional launcher supplies this flag. After the first turn, Herdr
can report the session ID. For an existing unlinked session, run `/status`
in its Emacs attachment, then `M-x agent-review-link-codex-session` while
the Session field is visible. Choose **New side chat…** to fork if you already
have a fresh chat.

**If a reply is missing**, open the agent’s side tab (the primary pane for
Propose) and check for a write-permission request. Each review uses a private
temporary directory. The agent writes its JSON reply there and Emacs removes
the directory on receipt or normal shutdown. If the agent cannot write there,
set `agent-review-reply-directory` to an existing directory writable by both
Emacs and the agent, then send a new request.

### Other commands

| Command | When to use it |
| --- | --- |
| `agent-review-agents` | Optional roster. Use `RET` to attach, `a` to answer, `p` to prompt, `m` for Magit or Dired, `o` for output, `n` to start, `g` to refresh, and `t` for the console. |
| `agent-review-comment` | Collect several annotated excerpts in a draft. Use `agent-review-open` to edit it and `agent-review-submit` to send the whole draft to a classic Herdr pane. |
| `agent-review-copy` | Copy a draft for another client, such as Herdr Core’s Agent Fleet composer. Drafts are ordinary buffers, one per worktree or source directory. |
| `agent-review-connect-ide` | Experimental Claude integration. Run in a Claude attachment, then enter `/ide` in Claude and select Emacs. One endpoint serves each checkout. Close the attachment or use `agent-review-disconnect-ide` to disconnect. |

## Read the code

| File | Start here for |
| --- | --- |
| [agent-review.el](agent-review.el) | Package entry point, agent roster, directory routing, terminal attachments, and attention requests. |
| [agent-review-thread.el](agent-review-thread.el) | Ask and Propose, source anchors, reply files, and applying a proposal. |
| [agent-review-side.el](agent-review-side.el) | Parent selection, provider fork arguments, and background chat startup. |
| [agent-review-treemacs.el](agent-review-treemacs.el) | Tree rows, status refresh, and activation. |
| [agent-review-links.el](agent-review-links.el) | Terminal links, Codex transcript lookup, and mouse forwarding. |
| [agent-review-tests.el](agent-review-tests.el) | Workflow and regression tests. Run `make test` with the package dependencies installed. |

To distribute a standalone archive, run `make package`. Recipients can use
`M-x package-install-file` on the resulting tarball in `dist/`.

The vendored modules provide the Ediff buffer
builder and optional Claude IDE server. Their license is in
[vendor/claude-code-ide/LICENSE](vendor/claude-code-ide/LICENSE) and ships in the
archive as `LICENSE.upstream`. [Pinned upstream source](https://github.com/manzaltu/claude-code-ide.el/tree/3e742ae7da47ef61091cc45d0f9e11172c376431)
