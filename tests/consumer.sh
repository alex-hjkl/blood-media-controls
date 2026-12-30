#!/usr/bin/env bash
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/library" "$tmp/app"
cp -R src native package.blood package.lock "$tmp/library"
(
    cd "$tmp/library"
    git init -q
    git add .
    git -c user.name=Test -c user.email=test@example.invalid commit -qm snapshot
    git tag v0.1.0
)
cp tests/lifecycle.blood.in "$tmp/app/lifecycle.blood"
cp examples/minimal.blood "$tmp/app/main.blood"
cd "$tmp/app"
cat >package.blood <<MANIFEST
Package {
    name: "app"
    ffi: Ffi {}
    toolchain: "0.0.28"
    caps: [.Net, .Clock, .Env, .Fs, .Random]
    deps: [Dep {
        name: "media"
        source: .Git { url: "file://$tmp/library", tag: "v0.1.0" }
        caps: [.Net, .Clock, .Env, .Fs, .Random]
        allow_ffi: true
    }]
    grants: [Grant {
        via: ["media", "bus"]
        source: .Git { url: "https://github.com/alex-hjkl/blood-bus.git" }
        caps: [.Net, .Clock, .Env, .Fs, .Random]
        allow_ffi: true
    }]
}
MANIFEST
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
