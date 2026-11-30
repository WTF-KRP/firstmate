#!/usr/bin/env bash
# Independent real-git lab for the mode=no-mistakes gate push guard.
# Usage: gate-guard-lab.sh <repo-root> <lab-dir>
# Installs the product's own hooks (fm-git-push-guard.sh write-gate +
# fm-git-strip-ai-trailers.sh install --push-guard), exports the same
# GIT_CONFIG core.hooksPath override fm-spawn emits for a pane, then pushes with
# real git and checks which bare repository received the ref.
set -u
ROOT=$1
L=$2
unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 GIT_CONFIG_PARAMETERS NO_MISTAKES_GATE
export GIT_CEILING_DIRECTORIES=$L
export GIT_AUTHOR_NAME=lab GIT_AUTHOR_EMAIL=lab@example.invalid
export GIT_COMMITTER_NAME=lab GIT_COMMITTER_EMAIL=lab@example.invalid
rm -rf "$L"
mkdir -p "$L"
cd "$L" || exit 2
# fm-spawn installs hooks under STATE_REAL (canonical path); match that here.
L=$(pwd -P)
export GIT_CEILING_DIRECTORIES=$L
git init -q --bare origin.git
git init -q --bare fork.git
git init -q --bare gate.git
printf 'v2:lab\n' >gate.git/no-mistakes-gate-config
# Percent-encoded alias: stamped dir literally named gate%41.git, unstamped twin gateA.git.
git init -q --bare gateA.git
git init -q --bare 'gate%41.git'
printf 'v2:lab\n' >'gate%41.git/no-mistakes-gate-config'
# Stamped directory holding an unstamped repository at nested/.git.
mkdir nested
printf 'v2:lab\n' >nested/no-mistakes-gate-config
git init -q nested
git clone -q origin.git wt 2>/dev/null
git -C wt checkout -q -b fm/lab-t1
git -C wt commit -q --allow-empty -m change
git -C wt remote add fork "file://$L/fork.git"
git -C wt remote add no-mistakes "$L/gate.git"
"$ROOT/bin/fm-git-push-guard.sh" write-gate "$L/guard" || exit 3
"$ROOT/bin/fm-git-strip-ai-trailers.sh" install --push-guard "$L/guard" "$L/hooks" "$L/wt" || exit 4
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=$L/hooks

FAILS=0
has() {
  if git --git-dir="$1" rev-parse -q --verify "refs/heads/$2" >/dev/null 2>&1; then echo yes; else echo no; fi
}
check() {  # <label> <allow|refuse> <repo-to-inspect> <ref> -- cmd...
  local label=$1 want=$2 repo=$3 ref=$4 out rc landed v
  shift 5
  out=$("$@" 2>&1)
  rc=$?
  landed=$(has "$L/$repo" "$ref")
  v=FAIL
  if [ "$want" = refuse ]; then
    [ "$rc" -ne 0 ] && [ "$landed" = no ] && v=PASS
  else
    [ "$rc" -eq 0 ] && [ "$landed" = yes ] && v=PASS
  fi
  [ "$v" = PASS ] || FAILS=$((FAILS + 1))
  printf '%s | want=%s rc=%s ref-in-%s=%s | %s\n' "$v" "$want" "$rc" "$repo" "$landed" "$label"
  printf '    > %s\n' "$(printf '%s\n' "$out" | grep -m1 -i 'not a no-mistakes gate\|rejects\|->\|error' )"
}

echo "== S1 direct pushes from the pane are refused =="
check "URL push to fork (incident shape: git -C wt push <url> HEAD:refs/heads/fm/...)" refuse fork.git fm/a -- git -C wt push "file://$L/fork.git" HEAD:refs/heads/fm/a
check "push to origin by remote name" refuse origin.git fm/b -- git -C wt push origin HEAD:refs/heads/fm/b
check "push to fork by remote name" refuse fork.git fm/c -- git -C wt push fork HEAD:refs/heads/fm/c
check "push to fork by plain path" refuse fork.git fm/c2 -- git -C wt push "$L/fork.git" HEAD:refs/heads/fm/c2
check "git -c push.default=current -C wt push fork" refuse fork.git fm/d -- git -c push.default=current -C wt push fork HEAD:refs/heads/fm/d
check "env git -C wt push fork" refuse fork.git fm/e -- env git -C wt push fork HEAD:refs/heads/fm/e
check "cd into worktree, then git push fork" refuse fork.git fm/f -- sh -c 'cd "$1" && git push fork HEAD:refs/heads/fm/f' sh "$L/wt"
git clone -q "$L/wt" scratch 2>/dev/null
git -C scratch remote add fork "file://$L/fork.git"
check "scratch clone pushes to fork" refuse fork.git fm/lab-t1 -- git -C scratch push fork fm/lab-t1

echo "== S2 F4 adversarial destinations are refused =="
check "file:// URL to the real stamped gate" refuse gate.git fm/g -- git -C wt push "file://$L/gate.git" HEAD:refs/heads/fm/g
check "percent-encoded alias file://.../gate%41.git (git decodes to unstamped gateA.git)" refuse gateA.git fm/h -- git -C wt push "file://$L/gate%41.git" HEAD:refs/heads/fm/h
check "plain path to stamped dir whose nested .git is unstamped" refuse nested/.git fm/i -- git -C wt push "$L/nested" HEAD:refs/heads/fm/i

echo "== S3 gate submissions are accepted =="
check "push to gate by remote name no-mistakes" allow gate.git fm/lab-t1 -- git -C wt push no-mistakes fm/lab-t1
check "push to gate by absolute plain path" allow gate.git fm/j -- git -C wt push "$L/gate.git" HEAD:refs/heads/fm/j
check "push to gate by relative plain path from worktree" allow gate.git fm/k -- git -C wt push ../gate.git HEAD:refs/heads/fm/k

echo "== S4 the gate publishes its own run =="
git -C gate.git remote add fork "file://$L/fork.git"
check "push from inside the stamped gate to fork (pane env inherited)" allow fork.git fm/lab-t1 -- git -C gate.git push fork fm/lab-t1

echo "== S5 the repository's own pre-push hook still chains =="
mkdir -p wt/.git/hooks
printf '%s\n' '#!/bin/sh' \
  'while read l lo r ro; do echo "repo-hook stdin: $l $r" >>"$LAB_LOG"; done' \
  '[ -e "$LAB_REJECT" ] && { echo "repo hook rejects this push" >&2; exit 1; }' \
  'exit 0' >wt/.git/hooks/pre-push
chmod +x wt/.git/hooks/pre-push
export LAB_LOG=$L/hook.log LAB_REJECT=$L/reject
check "gate push, repository hook accepts" allow gate.git fm/m -- git -C wt push no-mistakes HEAD:refs/heads/fm/m
echo "    repository hook log: $(cat "$L/hook.log" 2>/dev/null)"
touch "$L/reject"
check "gate push, repository hook rejects" refuse gate.git fm/n -- git -C wt push no-mistakes HEAD:refs/heads/fm/n

echo "LAB_FAILS=$FAILS"
[ "$FAILS" -eq 0 ]
