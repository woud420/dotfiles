#!/usr/bin/env bash
set -euo pipefail

python3 ci/lint/pins.py

actionlint -shellcheck= -pyflakes=

git ls-files -z -- '*.md' | xargs -0 npx --yes markdownlint-cli@0.50.1 --config ci/lint/markdown.json
git ls-files -z -- '*.md' | xargs -0 lychee --offline --include-fragments --no-progress

git config --file common/git/.gitconfig --list > /dev/null
# Verify the private source without fetching or reading its contents in public CI.
if [[ "$(git config --file .gitmodules --get submodule.private/skills.path)" != private/skills ]] ||
   [[ "$(git config --file .gitmodules --get submodule.private/skills.url)" != git@github.com:woud420/skills.git ]] ||
   ! git ls-files --stage -- private/skills | grep -Eq '^160000 [0-9a-f]+ 0[[:space:]]private/skills$'; then
  echo "Expected private/skills to be a pinned skills submodule." >&2
  exit 1
fi
jq -e 'any(.entries[]; .path == "../../.agents/skills")' common/antigravity/skills.json >/dev/null
python3 -m json.tool .vim/coc-settings.json > /dev/null
zsh -n common/shell/.zshrc
zsh -n common/shell/.gnu_aliases
git ls-files -z -- '*.sh' 'common/git/hooks/*' ':!common/git/hooks/*.md' 'common/shell/.bash*' 'common/shell/.gnu_aliases' 'linux/arch/.config/sway/scripts/*' 'linux/arch/bin/sway' |
  while IFS= read -r -d '' file; do
    case "$(head -n 1 "$file")" in
      *"/sh"|*" sh") sh -n "$file" ;;
      *) bash -n "$file" ;;
    esac
  done

git ls-files -z -- '*.py' | xargs -0 ruff check --isolated --target-version py312 \
  --select ANN401,ASYNC210,ASYNC220,ASYNC221,ASYNC222,ASYNC230,ASYNC251,B006,B904,B905,BLE001,DTZ001,DTZ003,DTZ005,DTZ006,PGH003,PGH004,RUF100,S110,S112,S113
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
files=()
while IFS= read -r -d '' file; do
  files+=("$file")
done < <(git ls-files -z -- '*.py')
report="$tmp/mypy.jsonl"
status=0
mypy --python-version 3.13 --follow-imports=skip --explicit-package-bases \
  --disallow-any-explicit --output json "${files[@]}" >"$report" || status=$?
if (( status != 0 )); then
  # Other type errors are outside the explicit-Any check.
  [[ $status == 1 && -s "$report" ]] || exit "$status"
  jq -s -e 'map(select(.code == "explicit-any" or .code == "syntax")) | . == [] or error(tostring)' "$report"
fi

# Give the standalone Python scripts a package root for discovery.
root="$tmp/scripts"
mkdir -p "$root"
git ls-files -z -- '*.py' | tar -cf - --null -T - | tar -xf - -C "$root"
cd "$root"
printf '[project]\nname = "dotfiles"\n' > pyproject.toml
deslop-please --lang python --ignore module-cycle,tangle,field-leak,shallow-module,wide-directory,long-file
