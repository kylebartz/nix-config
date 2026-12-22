# Git

Git identity is configured declaratively (Home Manager); never run `git config --global`
or change `user.*`, `core.hooksPath` or signing settings. Never skip hooks
(`--no-verify`, `git commit -n`): if a pre-commit hook rewrites files, re-stage and commit
again; if it fails, fix the cause.

# direnv

Never run `direnv allow` yourself: trusting an `.envrc` is Kyle's decision. If one is blocked,
say so and carry on without it, or ask Kyle.
