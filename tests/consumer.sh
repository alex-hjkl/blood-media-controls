#!/usr/bin/env bash
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
version=$(sed -n 's/^ *version: "\([^"]*\)"/\1/p' package.blood)
mkdir "$tmp/library" "$tmp/app"
cp -R src native package.blood package.lock "$tmp/library"
(
    cd "$tmp/library"
    git init -q
    git add .
    git -c user.name=Test -c user.email=test@example.invalid commit -qm snapshot
    git tag "v$version"
)
cp tests/lifecycle.blood.in "$tmp/app/lifecycle.blood"
cp examples/minimal.blood "$tmp/app/main.blood"
# Exercise the exact README manifest with a locally tagged source snapshot.
awk '/^```blood$/ { copy=1; next } copy && /^```$/ { exit } copy' README.md |
    sed "s|https://github.com/alex-hjkl/blood-media-controls.git|file://$tmp/library|" >"$tmp/app/package.blood"
cd "$tmp/app"
blood pkg lock
blood --frozen check
blood --frozen build --dev app.main -o client
blood --frozen build --dev app.lifecycle.main -o lifecycle
for program in client lifecycle; do
    if [[ $(uname) == Linux ]]; then dbus-run-session -- "./$program"; else "./$program"; fi
done
cp main.blood leak-source
sed '/defer media.Controls.close/d' main.blood >leak
mv leak main.blood
if blood --frozen check >log 2>&1; then exit 1; fi
grep -q linear_not_consumed log || { cat log; exit 1; }
cp leak-source main.blood
sed 's/defer media.Controls.close(move controls)/media.Controls.close(move controls)/' main.blood >reuse
mv reuse main.blood
if blood --frozen check >log 2>&1; then exit 1; fi
grep -Eq 'use_after_move' log || { cat log; exit 1; }
