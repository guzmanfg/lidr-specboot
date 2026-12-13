#!/usr/bin/env bash
# Copies the shared files of this repository into the template that the
# installer ships. With --check it changes nothing, and fails if they differ.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
template="packages/specboot/template"
shared_paths=(docs ai-specs .cursor/rules)

if [[ "${1:-}" == "--check" ]]; then
  has_changes=0
  for shared_path in "${shared_paths[@]}"; do
    diff -rq "$shared_path" "$template/$shared_path" || has_changes=1
  done
  if [[ "$has_changes" -ne 0 ]]; then
    echo "The template is out of date. Run packages/specboot/sync-template.sh"
    exit 1
  fi
  echo "The template is up to date."
  exit 0
fi

for shared_path in "${shared_paths[@]}"; do
  rm -rf "${template:?}/$shared_path"
  mkdir -p "$(dirname "$template/$shared_path")"
  # -L replaces links with the file they point to, because npm does not pack links.
  cp -RL "$shared_path" "$template/$shared_path"
done
echo "The template is up to date."
