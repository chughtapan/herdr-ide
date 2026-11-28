# Herdr IDE for Emacs

Select code in Emacs and ask your running Herdr agent about it. The question
opens in a side chat, so the agent can keep working on its original task.

## Install

Use Emacs 29.1 or later with classic Herdr running locally.

**Built-in package manager (package.el).** [Install the checkout and its dependencies](docs/usage.md#install-with-packageel).
If Treemacs, vterm, Magit, websocket, and transient are already installed,
you can load the checkout directly from your init file:

```elisp
(add-to-list 'load-path (expand-file-name "~/src/herdr-ide"))
(require 'herdr-ide)
```

**Existing straight.el setup.** Add this after your straight.el bootstrap:

```elisp
(straight-use-package
 '(herdr-ide :type nil :local-repo "~/src/herdr-ide"))
```

Use the path to your checkout in either example.

[Upgrade from agent-review](docs/usage.md#upgrading-from-agent-review) ·
[Install with package.el](docs/usage.md#install-with-packageel)

## Use it

1. **Find your agent.** Start it in Herdr as usual. In Treemacs, expand **Herdr
   agents** and press `RET` on its name to open its terminal or answer a request.
2. **Ask from the code.** Select a region or lines in one Magit hunk and run
   `M-x herdr-ide-ask`. The question goes to a side chat for that agent.
   Use `C-u` before the command to choose another agent in the checkout.
3. **Read the reply.** The answer appears beside your selection. Click it to read a
   longer reply or continue the side chat.

When an agent needs input, Emacs opens its request alongside your work.
Type the displayed choice (a digit, `y`, or `n`) in the request window.

For a Claude pane, choose Emacs in Claude’s `/ide` picker to use
[claude-code-ide selections and edit reviews](docs/usage.md#claude-ide-commands).
Ask works across agents independently of that connection.

[Choosing agents, side chats, and troubleshooting](docs/usage.md) · [Working on the package](docs/development.md)
