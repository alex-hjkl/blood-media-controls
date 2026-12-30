# blood-media-controls

Use the Blood version pinned in package.blood. Run `just setup`, `just check`
and `just test`. Run `just release-check` before tagging. See DEVELOPMENT.md
for native dependencies and platform tests.

- Keep playback decisions in the application. Treat incoming commands as requests.
- Use blood-bus for Linux and run integration tests on private buses only.
- Keep native callbacks independent of session lifetime. Regenerate native/types.h
  with `python3 tools/bridge.py` when changing the bridge layout or command keys.
- Update the capability matrix and consumer examples when changing the API.
- Use `just bump VERSION` for version changes. Only run `just release` when
  explicitly asked to push a release tag.
