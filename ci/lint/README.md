# Lint checks

Run `make lint-tools` once and after pin changes. Run `make lint-all` from the repository root.
Stage new files before checking locally so Git can see them.
The Lint job uses the pull request base or the previous push commit.
Local runs use the remote default branch when available, then the first parent.
Use `LINT_BASE=HEAD^ make lint-all` to replay a single commit. Fetch the base first in shallow clones.

## New code

The module cycle check covers Python imports in tracked scripts. The temporary
package root keeps shell sourcing and private skill content out of that check.

- jscpd compares production clones with the merge base at five lines and 50 tokens.
  Test trees, fixture directories, dependencies and build output are excluded.
- `new_code.py` matches diagnostics by path, rule and source line text, keeping repeated occurrences. A moved line keeps its allowance. Editing that line can require fixing an existing finding.
- complexipy fails new or more complex Python functions above 15.
- Ruff checks `C901`, `PLW1510`, `PLW1514`.
- ShellCheck compares SC2086 in the three legacy Waybar modules (weather, system-graph, spotify)
  against the base. The regular shellcheck target still checks other scripts directly.

## Updating tools

The skill checks read the Git submodule entry and Antigravity discovery path only.
They require no private checkout. Validate skill content in its source repository.

Update every platform row in `tools.lock` from the same upstream release.
Verify each archive against upstream checksums before changing the recorded SHA-256.
`python3 ci/lint/pins.py` checks coverage and release consistency.
`make lint-tools` verifies the downloaded archive for this machine.
Keep package versions exact, then run `make lint-all` and test a known violation before merging.
