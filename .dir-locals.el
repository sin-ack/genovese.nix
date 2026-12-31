;;; Directory Local Variables            -*- no-byte-compile: t -*-
;;; For more information see (info "(emacs) Directory Variables")

((nix-mode . ((apheleia-formatter . nixfmt)))
 (nix-ts-mode . ((tab-width . 2)
                 (apheleia-formatter . nixfmt)))
 (rustic-mode . ((lsp-rust-features . "all")
                 (lsp-rust-analyzer-cargo-watch-command . "clippy"))))
