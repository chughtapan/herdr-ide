# Using Agent Review

## Choose an agent or conversation

Ask and Propose use the current line when no region is active. You can also
select lines in a single Magit diff hunk. Emacs finds agents in the file’s
Git worktree or, outside Git, the nearest enclosing directory with a live agent.
If several match, choose one by name. Open an agent in Treemacs to use it for
subsequent questions, or use `C-u` before Ask or Propose to choose again.

**Ask** opens or reuses a side chat. A tab labeled **fork** starts with the
parent’s conversation so far (supported for Codex, Claude, and OpenCode).
A **fresh** tab starts with your question and excerpt. Choose **Continue in
side chat** in a reply, or run `M-x agent-review-side-chats` to switch topics.
Set `agent-review-questions-in-side-chats` to `nil` to ask in the parent pane.

**Propose** asks the primary agent for an edit to one file, including unsaved
changes. Quit Ediff with `q`, then choose **Apply to buffer** or **Decline**.
If the file has changed since the request, ask for a new proposal.

## If a reply hasn’t appeared

Run `M-x agent-review-read-reply` in the checkout to inspect the question.
If Herdr shows a blocked agent, run `M-x agent-review-answer-request` to see
what it needs. An agent may ask permission to write its answer to `reply.json`.
If it cannot write to the requested location, set `agent-review-reply-directory`
to an existing directory writable by both Emacs and the agent, then ask again.

You can still read the answer if you edited the selection or closed its buffer.
Review history lasts until Emacs exits. Side chats remain available in Herdr.

## Use an agent terminal

Click an agent in Treemacs or press `RET`. Its terminal uses vterm’s native
module. Scroll with the wheel or Page Up and Page Down. Click **Back to bottom**
to follow output, or use `C-c C-t` to copy text. Click a link or press
`C-x C-o` to open it. Shift+Left goes to the agent.

On a blocked row, `RET` opens the request in Emacs Help. **Send key…** sends
a choice. **Insert text…** pastes an answer. Use **Refresh** to check whether
the agent is waiting for Enter. Toggle attention updates with
`M-x agent-review-notifications-mode`.

Choose **Open Herdr console** for the full TUI or **Start agent…** to launch
from Emacs. The optional `M-x agent-review-agents` roster also offers
`p` to prompt, `o` for output, `m` for Magit or Dired, and `g` to refresh.

## Codex side chats

To fork the main conversation, enable the Herdr Codex integration and launch
`codex --no-daemon` in Herdr. The Emacs launcher supplies the flag. Herdr
can identify the session after its first turn.

If an existing session opens a **fresh** chat and you wanted its history,
enter `/status` in the parent’s Emacs attachment. While the Session field is
visible, run `M-x agent-review-link-codex-session`, then choose **New side
chat…** in `M-x agent-review-side-chats`.

## Claude IDE commands

To share a selection directly with Claude, open its terminal from Treemacs
and run `M-x agent-review-connect-ide`. In Claude, enter `/ide` and select
the Emacs endpoint with the displayed port.

Select lines in the same project (the same directory outside a project) and run
`M-x claude-code-ide-insert-at-mentioned`. The reference appears in Claude’s
prompt. Claude can also open its own Ediff reviews. One endpoint serves each
checkout. Closing the attachment or running `M-x agent-review-disconnect-ide`
disconnects it. [Upstream Claude IDE guide](https://github.com/manzaltu/claude-code-ide.el/blob/3e742ae7da47ef61091cc45d0f9e11172c376431/README.org)

## Collect comments in a draft

Use `M-x agent-review-comment` on each excerpt, then `M-x agent-review-open`
to edit the collected draft. Run `M-x agent-review-submit` to send it to a
classic Herdr pane, or `M-x agent-review-copy` to paste it into another client.

## Install with package.el

Enable MELPA in `package-archives` and run `M-x package-refresh-contents`.
Use `C-u M-x package-vc-install-from-checkout`, choose the checkout directory,
and enter `agent-review` at the package-name prompt. If you received a
release tarball, install it with `M-x package-install-file`.

If Treemacs reports **Herdr unavailable**, try `herdr agent list` in your shell.
If that succeeds, set `agent-review-herdr-program` in your init file to the
absolute path printed by `command -v herdr`.
