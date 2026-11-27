# Agent Review for Emacs

Select code in Emacs and ask your running Herdr agent about it. The question
opens in a side chat, so the agent can keep working on its original task.

## Install

Use Emacs 29.1 or later with classic Herdr running locally. If you use
straight.el, add this to your init file with the path to your checkout:

```elisp
(straight-use-package
 '(agent-review :type nil :local-repo "~/src/emacs-agent-review"))
```

Evaluate the form or restart Emacs. [Install with the built-in package manager](docs/usage.md#install-with-packageel).

## Use it

- **Ask about code.** In a file the agent is working on, select a region and run
  `M-x agent-review-ask`. Try “Why is this fallback needed?” Click **Side chat
  replied** beside the selection to read the answer, or use `M-x agent-review-read-reply`.
- **Review an edit.** Run `M-x agent-review-propose` on the code you want changed.
  Open the reply and choose **Compare in Ediff**. Apply the change to your buffer
  and save when you’re satisfied.
- **Visit an agent.** Open Treemacs, expand **Herdr agents**, and press `RET`
  on its name. If it’s waiting for input, Emacs opens the request.

[Choosing agents, side chats, and troubleshooting](docs/usage.md) · [Working on the package](docs/development.md)
