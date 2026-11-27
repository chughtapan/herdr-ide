# Working on Agent Review

Run `make test` from the checkout with the Emacs package dependencies installed.
Run `make package` to build an installable archive in `dist/`.

## Follow a review request

1. `agent-review.el` matches the current buffer’s directory to live Herdr
   panes. It also manages terminal attachments and attention requests.
2. `agent-review-thread.el` captures the selection. For Ask,
   `agent-review-side.el` resolves or starts a side conversation. Propose
   uses the parent pane and snapshots the visited file.
3. The agent publishes its reply by renaming a temporary JSON file.
   `agent-review-thread.el` reads it and anchors the reply in the source buffer.
   Applying a proposal checks the current buffer and visited file’s modification time.

Treemacs rows live in `agent-review-treemacs.el`. Terminal link lookup and
mouse forwarding live in `agent-review-links.el`. The regression suite is
`agent-review-tests.el`.

## Upstream integration

All providers use the diff-buffer builder from `claude-code-ide.el`.
Connected Claude panes also use its IDE server, selection tracking, and
native diff handlers. Its native diff handler returns the decision to Claude
over the requesting session. Herdr proposals instead return candidate text
for the user to apply in Emacs.

The bundled upstream modules and license live in `lisp/` in the checkout.
The archive includes the license as `LICENSE.upstream`.
[Pinned upstream revision](https://github.com/manzaltu/claude-code-ide.el/tree/3e742ae7da47ef61091cc45d0f9e11172c376431)
