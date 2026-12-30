set positional-arguments

default:
    @just --list

# Fetch pinned packages. Blood installs a missing pinned compiler.
[group('tools')]
setup:
    BLOOD_TOOLCHAIN_AUTO=1 blood pkg fetch
    just doctor

[group('tools')]
doctor:
    #!/usr/bin/env bash
    set -euo pipefail
    expected=$(sed -n 's/.*toolchain: "\([^"]*\)".*/\1/p' package.blood)
    version=$(blood version)
    echo "$version"
    if [[ "$version " != "blood $expected "* ]]; then
        echo "Expected Blood $expected from package.blood. Run just setup or check BLOOD_TOOLCHAIN." >&2
        exit 1
    fi
    python3 --version
    git --version
    "${BLOOD_CC:-clang}" --version

# Verify the locked package and native declarations.
check:
    blood --frozen check
    blood --frozen lint
    python3 tools/bridge.py --check

# Run Blood tests with optional filters.
test *args:
    blood --frozen test "$@"

# Build the standalone players. Pass --release or --bus PATH as needed.
examples *args:
    python3 examples/build.py "$@"

# Run the silent player with system controls.
demo:
    python3 examples/build.py --only demo
    ./build/demo

# Test MPRIS on a private session bus, optionally with --bus PATH.
[linux]
mpris *args:
    python3 examples/build.py "$@"
    dbus-run-session -- /usr/bin/python3 tests/mpris.py
    /usr/bin/python3 tests/disconnect.py

# Run all Unix checks, including native interop, sanitizers and fuzzing.
ci:
    bash tests/ci.sh


# Verify the release locally without pushing.
release-check: versions ci

version := `sed -n 's/^ *version: "\([^"]*\)"/\1/p' package.blood`

[private]
versions:
    @grep -Fq "setup-blood@v$(sed -n 's/.*toolchain: "\([^"]*\)".*/\1/p' package.blood)" .github/workflows/ci.yml
    @grep -Fq 'blood-media-controls.git", tag: "v{{version}}"' README.md
    @if [[ "${GITHUB_REF_TYPE:-}" == tag ]]; then test "$GITHUB_REF_NAME" = "v{{version}}"; fi

# Update the package version and the installation example for review.
[group('release')]
bump next:
    #!/usr/bin/env bash
    set -euo pipefail
    [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
    python3 - "$1" '{{version}}' <<'PY'
    from pathlib import Path
    import sys
    new, old = sys.argv[1:]
    changes = {}
    for file, pattern in [('package.blood', 'version: "{}"'), ('README.md', 'blood-media-controls.git", tag: "v{}"')]:
        path = Path(file)
        text = path.read_text()
        if text.count(pattern.format(old)) != 1:
            sys.exit(f"Expected exactly one version marker in {file}")
        changes[path] = text.replace(pattern.format(old), pattern.format(new))
    for path, text in changes.items():
        path.write_text(text)
    PY
    just versions

# Push the checked tag. GitHub Actions creates a draft after all platforms pass.
[confirm]
[group('release')]
release: versions check test
    #!/usr/bin/env bash
    set -euo pipefail
    [[ "$(git branch --show-current)" == main && -z "$(git status --porcelain)" ]] || {
        echo "Release requires a clean main branch" >&2
        exit 1
    }
    tag='v{{version}}'
    if git show-ref --verify --quiet "refs/tags/$tag" || [[ -n "$(git ls-remote origin "refs/tags/$tag")" ]]; then
        echo "Tag $tag already exists" >&2
        exit 1
    fi
    git push --atomic origin HEAD:refs/heads/main "HEAD:refs/tags/$tag"
    git fetch origin "refs/tags/$tag:refs/tags/$tag"
