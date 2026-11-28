# Herdr IDE for Emacs

Open a running Herdr agent beside your code. Ask a question about a selection
in a side chat while the agent continues its main task. When an agent needs
input, answer in Emacs.

## Install

Use Emacs 29.1 or later with classic Herdr running locally.

**With package.el**, enable MELPA for the dependencies and evaluate this form
once. Emacs downloads the package and activates it on subsequent launches.

```elisp
(require 'package)
(add-to-list 'package-archives '("melpa" . "https://melpa.org/packages/") t)
(package-refresh-contents)
(package-vc-install '(herdr-ide :url "https://github.com/chughtapan/herdr-ide"))
```

**With straight.el**, add this to your init file after the straight.el bootstrap.

```elisp
(straight-use-package
 '(herdr-ide :type git :host github :repo "chughtapan/herdr-ide"))
```

[Load a local checkout](docs/usage.md#install-with-packageel)

## Work with an agent

- **Open a conversation.** In `M-x treemacs`, expand **Herdr agents** and
  press `RET` on an agent. Its terminal opens beside your source. Type there
  to continue the main conversation.
- **Start an agent.** Choose **Start agent**. A new terminal opens beside your code
  in the editing buffer’s directory. Type your first message whenever you’re ready. The default
  provider is Codex. Customize `herdr-ide-default-agent` to change it.
- **Ask in a side chat.** Select source lines or part of a Magit
  hunk and run `M-x herdr-ide-ask`. The answer appears beside the selection.
  Click it to read more or continue the side chat.
- **Answer a request.** When Herdr reports that an agent needs input, Emacs
  displays the request and keeps your keyboard focus where it was. In the
  request window, type the displayed digit, `y`, or `n`.

For a Claude pane, choose Emacs in Claude’s `/ide` picker to share selections
automatically and review Claude’s edits in Ediff.

[Agent routing, edit reviews, and troubleshooting](docs/usage.md)

The terminal panel and Claude edit reviews use [claude-code-ide.el](https://github.com/manzaltu/claude-code-ide.el/tree/3e742ae7da47ef61091cc45d0f9e11172c376431).
