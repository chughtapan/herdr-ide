# Using Herdr IDE

## Choose an agent or conversation

Ask and Propose use the current line when no region is active. You can also
select lines in a single Magit diff hunk. Emacs finds agents in the file’s
Git worktree or, outside Git, the nearest enclosing directory with a live agent.
If several match, choose one by name. Open an agent in Treemacs to use it for
subsequent questions, or use `C-u` before Ask or Propose to choose again.

**Ask** opens or reuses a side chat. A tab labeled **fork** starts with the
parent’s conversation so far (supported for Codex, Claude, and OpenCode).
A **fresh** tab starts with your question and excerpt. Choose **Continue in
side chat** in a reply, or run `M-x herdr-ide-side-chats` to switch topics.
Set `herdr-ide-questions-in-side-chats` to `nil` to ask in the parent pane.

**Propose** sends an edit request to the primary pane. For a saved file and a
connected Claude pane with IDE diffs enabled, choose **y** to hand the edit
to Claude or **n** to preview a snapshot. Claude handles native edits under
its own permission settings. When Claude requests a diff, review it in Ediff
and return your decision to Claude. In an auto-accept permission mode, Claude
may apply edits directly. Use a mode that asks before editing for interactive
review.

Other providers, disconnected panes, and files with unsaved edits use a
snapshot proposal. Open the reply, choose **Compare in Ediff**, quit with
`q`, then choose **Apply to buffer** or **Decline**. Save the buffer when
ready. If the file changed since the request, ask for a new proposal.

## If a reply hasn’t appeared

Run `M-x herdr-ide-read-reply` in the checkout to inspect the question.
When Herdr reports a blocked agent, its request opens automatically without
moving keyboard focus. Run `M-x herdr-ide-answer-request` to reopen it. An agent may ask permission to write its answer to `reply.json`.
If it cannot write to the requested location, set `herdr-ide-reply-directory`
to an existing directory writable by both Emacs and the agent, then ask again.

You can still read the answer if you edited the selection or closed its buffer.
Review history lasts until Emacs exits. Side chats remain available in Herdr.

## Use an agent terminal

Click an agent in Treemacs or press `RET`. Its terminal opens in the Claude
Code IDE panel, on the right by default. Customize `claude-code-ide-window-side`
for its position and `claude-code-ide-focus-on-open` for keyboard focus.
The terminal uses vterm’s native module. Scroll with the wheel or Page Up and Page Down. Click **Back to bottom**
to follow output, or use `C-c C-t` to copy text. Click a link or press
`C-x C-o` to open it. Shift+Left goes to the agent.

On a blocked row, `RET` reopens the request. Type a digit, `y`, or `n` in
the request window to send that choice. **Send key…** handles other keys. **Insert text…** pastes an answer. Use **Refresh** to check whether
the agent is waiting for Enter. Toggle attention updates with
`M-x herdr-ide-notifications-mode`.

Choose **Open Herdr console** for the full Herdr interface. To start an agent,
visit a file in its working directory and run `M-x herdr-ide-start`, or choose
**Start agent…** in Treemacs. Enter the initial task. Use
`C-u M-x herdr-ide-start` to choose a different directory or provider for
this launch. The new agent appears in the roster under its task-derived name.

## Codex side chats

To fork the main conversation, enable the Herdr Codex integration and launch
`codex --no-daemon` in Herdr. The Emacs launcher supplies the flag. Herdr
can identify the session after its first turn.

If an existing session opens a **fresh** chat and you wanted its history,
enter `/status` in the parent’s Emacs attachment. While the Session field is
visible, run `M-x herdr-ide-link-codex-session`, then choose **New side
chat…** in `M-x herdr-ide-side-chats`.

## Claude IDE commands

Open the parent Claude terminal from Treemacs. Emacs offers an IDE endpoint.
In Claude, enter `/ide` and choose Emacs at the port shown in the echo area.
Use `M-x herdr-ide-connect-ide` in the attachment to see its port again or
retry the connection.

Select lines in the same project (the same directory outside a project) and run
`M-x claude-code-ide-insert-at-mentioned`. The reference appears in Claude’s
prompt. Claude can also open its own Ediff reviews. One endpoint serves each
checkout. Closing the attachment or running `M-x herdr-ide-disconnect-ide`
disconnects it. [Upstream Claude IDE guide](https://github.com/manzaltu/claude-code-ide.el/blob/3e742ae7da47ef61091cc45d0f9e11172c376431/README.org)

## Install with package.el

For a local checkout, enable MELPA in `package-archives` and run
`M-x package-refresh-contents`.
Use `C-u M-x package-vc-install-from-checkout`, choose the checkout directory,
and enter `herdr-ide` at the package-name prompt. If you received a
release tarball, install it with `M-x package-install-file`.

If the dependencies are already installed, load a checkout directly in your
init file with the path to your clone.

```elisp
(add-to-list 'load-path (expand-file-name "~/src/herdr-ide"))
(require 'herdr-ide)
```

If Treemacs reports **Herdr unavailable**, try `herdr agent list` in your shell.
If that succeeds, set `herdr-ide-herdr-program` in your init file to the
absolute path printed by `command -v herdr`.

## Upgrading from agent-review

Replace the old init declaration with the `herdr-ide` recipe and keep the
path to your existing checkout. If you installed the old package with
package.el, disable its old autoloads by adding
`(add-to-list 'package-load-list '(agent-review nil))` after loading
`package` in `early-init.el`, or uninstall the old archive installation.
Keep the source checkout for a local VC install. Update key bindings from
`agent-review-ask` and `agent-review-propose` to `herdr-ide-ask` and
`herdr-ide-propose`. Use the same prefix change for your other retained
commands and settings. Restart Emacs to load the new autoloads.

Use Treemacs for the roster and Ask for questions about selected lines.
The earlier dashboard and draft collection commands were retired. Herdr
keeps its existing panes and side chats. Review overlays and pending replies
belong to the Emacs session, so finish reading them before restarting.
