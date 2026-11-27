# Agent Review for Emacs

Keep your coding agents running in Herdr. From a source buffer or a Magit diff,
select a few lines and ask the agent about them. The reply appears beside the
selection. You can also request an edit, compare it in Ediff, and apply it to
your buffer when you’re ready.

## Quick start

With Emacs 29.1 or newer, classic Herdr running locally, and straight.el
already set up, add this to your `init.el`. Use the path where you keep this
checkout:

```elisp
(straight-use-package
 '(agent-review :type nil :local-repo "~/src/emacs-agent-review"))
```

Evaluate the form or restart Emacs.

### Ask about a line of code

1. Pick an agent you already have running in Herdr. In Emacs, visit a source
   file from its checkout and put point on a line you want explained. You can
   also select several lines or part of a Magit diff hunk.
2. Run **`M-x agent-review-ask`**, type a question such as “Why is this
   fallback needed?”, and press `RET`. If Emacs offers several agents, pick
   the one doing the work. Your question goes to a background side chat.
3. Keep reading. When **Side chat replied** appears beside the code, click it.
   From the keyboard, use **`M-x agent-review-read-reply`**. That command
   also shows a pending question and keeps the original excerpt if the buffer
   changes.

If the agent asks permission to write `reply.json`, run
`M-x agent-review-answer-request` and inspect the request. Once the agent
publishes its answer, the inline link appears.

To open a live terminal, expand **Herdr agents** in `M-x treemacs` and
press `RET` on an agent. Live terminals use vterm’s native module.

## Review code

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

### Use Claude’s native selection and diff tools

For a conversation in the main Claude pane, you can use the bundled
`claude-code-ide.el` integration directly:

1. Open the Claude agent from Treemacs. In that terminal buffer, run
   `M-x agent-review-connect-ide`. In Claude, enter `/ide` and choose the
   Emacs endpoint with the port shown in the echo area.
2. Visit a file in the same Emacs project (in a plain directory, use a file
   in the agent’s directory). Select some lines and run
   **`M-x claude-code-ide-insert-at-mentioned`** to insert a reference to
   those lines into Claude’s prompt. Then type your question in Claude.
3. When Claude requests an IDE diff, its upstream handler opens Ediff.
   Quitting the comparison lets you accept or reject the change for Claude.

One Claude IDE endpoint serves each checkout. Close the attachment or run
`M-x agent-review-disconnect-ide` to disconnect. For an inline reply in the
source buffer or a side conversation with another provider, use **Ask**.

## Other installation options

**Using the built-in package manager?** Enable MELPA in `package-archives`
and refresh the index with `M-x package-refresh-contents`. In the checkout,
open this README and evaluate
`(package-vc-install-from-checkout default-directory "agent-review")`.
Emacs links the checkout and installs its dependencies.

**Treemacs shows Herdr unavailable?** Check `herdr agent list` in a shell.
If it works there, set `agent-review-herdr-program` in your init file to the
absolute path printed by `command -v herdr`.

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

All providers use the upstream diff-buffer builder. On a connected Claude
pane, upstream also handles selection tracking, file references, and native
IDE diffs. Agent Review handles Herdr pane routing, side chats, and the
explicit apply-to-buffer action for proposals. The upstream license is in
[lisp/LICENSE](lisp/LICENSE) and ships in the
archive as `LICENSE.upstream`. [Pinned upstream source](https://github.com/manzaltu/claude-code-ide.el/tree/3e742ae7da47ef61091cc45d0f9e11172c376431)
