# Parity vectors (iOS ↔ Android)

Input → expected-output pairs that **both** apps run: `HANativeTests/Parity*Tests.swift` and the Android
`:core` tests (`ParityVectorsTest` per area). A divergence makes one side red, like `schema-parity.json` for plugins.

One file per area (`visibility.json`, `actions.json`, `format.json`, `route.json`, …):

```json
{
  "area": "visibility",
  "$comment": "What each fn means and its input shape.",
  "context": { "entities": { "light.l": { "s": "on", "a": {} } }, "locale": "en", "now": "2026-12-01T09:41:00Z" },
  "cases": [
    { "name": "state matches", "fn": "check", "input": { "condition": "state", "entity": "light.l", "state": "on" }, "expected": true },
    { "name": "hu", "fn": "stateText", "context": { "locale": "hu" }, "input": { "entity": "light.l" }, "expected": "Be" }
  ]
}
```

- `context` (file level) is the default for every case; a case's own `context` is merged over it key by key
  (`entities` merge per entity id).
- `entities`: id → `{ "s": state, "a": attributes, "dp": display precision, "lc": last_changed ISO, "lu": last_updated ISO }`
  (the `subscribe_entities` shape plus `dp`). An id missing from the map is a missing entity.
- `locale`: `en` or `hu` (default `en`); time zone is always Europe/Budapest; `now` defaults to the pinned
  `2026-12-01T09:41:00Z`.
- `fn` is area-specific; the area's `$comment` documents each one. `expected` is plain JSON; numbers compare with
  `tolerance` (case or file level, default 1e-9).
- Vectors start as straight translations of existing `HANativeTests` cases (name them after the test). The Swift
  test files keep running; vectors are the shared subset, not a replacement.
