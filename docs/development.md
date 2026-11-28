# Working on Herdr IDE

Run `make test` from the checkout with the Emacs package dependencies installed.
Run `make package` to build an installable archive in `dist/`.

## Follow a review request

1. `herdr-ide.el` matches the current buffer’s directory to live Herdr
   panes. It also manages terminal attachments and attention requests.
2. `herdr-ide-thread.el` captures the selection. For Ask,
   `herdr-ide-side.el` resolves or starts a side conversation. Propose
   routes an edit request to the connected Claude pane or creates a snapshot
   for a portable proposal.
3. For side questions and snapshot proposals, the agent publishes its reply by renaming a temporary JSON file.
   `herdr-ide-thread.el` reads it and anchors the reply in the source buffer.
   Applying a proposal checks the current buffer and visited file’s modification time.

Treemacs rows live in `herdr-ide-treemacs.el`. Terminal link lookup and
mouse forwarding live in `herdr-ide-links.el`. The regression suite is
`herdr-ide-tests.el`.

## Upstream integration

Herdr agent terminals use the side panel from `claude-code-ide.el`. Snapshot
proposals use its diff-buffer builder.
Connected Claude panes also use its IDE server, selection tracking, and
native diff handlers. Its native diff handler returns the decision to Claude
over the requesting session. Snapshot proposals return candidate text
for the user to apply in Emacs.

The bundled upstream modules and license live in `lisp/` in the checkout.
The archive includes the license as `LICENSE.upstream`.
[Pinned upstream revision](https://github.com/manzaltu/claude-code-ide.el/tree/3e742ae7da47ef61091cc45d0f9e11172c376431)
