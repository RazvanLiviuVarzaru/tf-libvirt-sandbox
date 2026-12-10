#!/usr/bin/env bash
# Job for run.sh: clone a git repo at a commit and run a script from it.
#
#   ./scripts/vm/run.sh -v VM [-e NAME=value]... -x jobs/example/git-script.sh -- REPO COMMIT PATH/IN/REPO [ARGS...]
#
# COMMIT can be a full or short SHA, a branch or a tag.
# The script runs from its own folder in the clone (so it can source its
# neighbours, e.g. . ./lib.sh). Optional settings (pass with run.sh -e):
#   GIT_JOB_WORKDIR=dir   folder to run from instead, relative to the repo root ("." = root)
#   GIT_JOB_DIR=path      where to clone (default: ~/work)
# Variables set with run.sh -e are inherited by the script.
set -euo pipefail

[[ $# -ge 3 ]] || { echo "usage: git-script.sh REPO COMMIT PATH/IN/REPO [ARGS...]" >&2; exit 2; }
repo=$1 commit=$2 script=${3#./}
shift 3
dest=${GIT_JOB_DIR:-$HOME/work}

rm -rf "$dest" && mkdir -p "$dest" && cd "$dest"
git init -q .
git remote add origin "$repo"
if git fetch -q --depth 1 origin "$commit" 2>/dev/null; then
  git checkout -q --detach FETCH_HEAD
else   # short SHA, or a ref the server won't serve shallowly
  git fetch -q origin '+refs/heads/*:refs/remotes/origin/*' '+refs/tags/*:refs/tags/*'
  if git rev-parse -q --verify "origin/$commit^{commit}" >/dev/null; then
    git checkout -q --detach "origin/$commit"
  else
    git checkout -q --detach "$commit"
  fi
fi
echo "git-script: $repo @ $commit = $(git rev-parse HEAD)"

[[ -f $script ]] || { echo "git-script: $script not found in the repo" >&2; exit 1; }
workdir=${GIT_JOB_WORKDIR:-$(dirname "$script")}
[[ -d $workdir ]] || { echo "git-script: folder $workdir not found in the repo" >&2; exit 1; }

cd "$dest/$workdir"
echo "git-script: running $script from $workdir"
exec bash "$dest/$script" "$@"
