EMACS ?= emacs

.PHONY: package test
package:
	$(EMACS) -Q --batch -l build-aux/build-package.el

test:
	$(EMACS) -Q --batch --eval "(progn (require 'package) (package-initialize))" -L . -l agent-review-tests -f ert-run-tests-batch-and-exit
