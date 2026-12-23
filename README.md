# Otthon – native iOS client (prototype)

A SwiftUI app that fetches the HA Lovelace dashboard config over WebSocket and renders it natively (live states, `subscribe_entities`).
No external dependencies. iOS 18+, Xcode 27.

## Running
- **Your own phone:** open `HANative.xcodeproj`, Signing & Capabilities → Team: your own Apple ID (a free one works too,
  but then it has to be reinstalled every 7 days), then pick the iPhone and Run.
- On first launch (and after sign-out) an **onboarding** runs (`Views/Onboarding/`): welcome → server (local address,
  optionally a Nabu Casa address, then **Sign in** on HA's own login page – password + MFA, OAuth; on the remote address if
  there is one, otherwise on the local one) → home Wi-Fi (location access, current SSID) → push notifications → Music (only
  with Music Assistant) → dashboard order with per-dashboard card compatibility (`Lovelace/DashboardCompatibility.swift`).
  Wi-Fi, push and dashboards can be skipped. The store starts right after sign-in and is handed to the app, so nothing
  loads twice. UserDefaults `onboarding_done`; installs signed in before the onboarding existed skip it (one-time migration). The refresh token stays in the Keychain, the 30-minute access
  token only in memory (`Core/HAAuth.swift`; in the foreground it is refreshed 5 minutes before expiry, a revoked token brings up the
  re-login screen). The `client_id` is `https://auth.homatic.app/` – a Cloudflare Worker, source: `../auth-page/` (`npx wrangler deploy`).
  Under "Enter token" a **long-lived token** (HA → Profile → Security) can still be entered; older installs keep using it.
  Debug: `HA_AUTH_EXPIRED=1` – the access token always counts as expired (every connect refreshes), the log shows the timings.
- **Simulator (debug):** can also be launched with the `HA_URL`, `HA_TOKEN`, `HA_DASHBOARD` environment variables
  (`SIMCTL_CHILD_*` for `simctl launch`) – these are not saved.

## Architecture
- **Local / remote:** Profile → Server → Addresses. On Wi-Fi/Ethernet it first checks, without the token, whether the local address
  answers like HA (`GET /api/` → 401, max 2.5 s); if so it connects there, otherwise to Nabu Casa. On cellular it goes remote right away.
  It decides again on network changes (NWPathMonitor) and when coming to the foreground. If the local address rejects the token
  (someone else's HA), it switches to remote.
  There is no SSID-based decision: the free (personal) Apple team doesn't support the "Access WiFi Information" capability.
- **Client certificate (mTLS)** (`Shared/Core/ClientCertificate.swift`): for a server behind a proxy that asks for one.
  Profile → Server → Client certificate, or in the onboarding's server step: a `.p12` / `.pfx` + its password, kept in the
  shared Keychain group (`ThisDeviceOnly`; app, widgets, notifications), deleted on sign-out after the token is revoked.
  Only the sessions that talk to HA present it (`HATLSDelegate`, `URLSession.ha()` / `.haShared`: socket, auth, route
  check, REST, Siri / widgets, MJPEG, pictures via `HAAsyncImage` – plain `AsyncImage` can't), and only when the server
  asks; the web views (iframe card, HA settings) only to the HA host. AVPlayer can't present one at all, so HLS cameras and
  Frigate clips go through `CertificateAssetLoader` (WebKit's undocumented `AVURLAssetUseClientURLLoadingExclusively` /
  `…RequiresCustomURLLoadingKey` options hand every request, segments too, to the resource loader – HA's own app does the
  same). The login runs in an in-app web view then (`InAppLogin`): the browser sheet can't present the certificate.
  A refused connection says nothing certificate-specific (TLS 1.3: "connection lost"; proxies: 400 / 403), so the error
  message comes from the challenge: the server asked and none was set.
  Debug: `HA_CLIENT_CERT=<.p12 path>` + `HA_CLIENT_CERT_PASSWORD` (with `HA_URL` / `HA_TOKEN`), in memory only.
- **Sliders:** tap on the slider → +/- buttons; drag on the slider; long-press anywhere on the card and drag left/right to adjust
  (released without moving: hold_action). For lights, a tap outside the slider = toggle.
- **Siri / Shortcuts** (`Intents/`, App Intents – no extension or Siri entitlement needed): switch, on/off, open/unlock,
  scene/script, state query. The phrases are English (`AppShortcuts.xcstrings`; Siri doesn't speak Hungarian), e.g.
  "Turn on *nappali lámpa* in Homatic". The entity list is saved into the app container after every connect
  (`siri-catalog.json`, without hidden and diagnostic entities), so Siri sees it without the UI or the server. What Siri may
  use is decided under **Profile → Siri, Widgets & Shortcuts** (nothing by default): "All" per category (entities added later too),
  and on/off one by one (`Intents/SiriExposure.swift`, UserDefaults `siri_exposure`; nothing changes in HA). A saved shortcut
  won't run a disabled entity either; name matching is case- and accent-insensitive. At run time, if the app is in the foreground
  and connected, its socket is used, otherwise a REST request (`Core/HAQuickClient.swift`) with the same local/remote routing.
  Unlocking a lock / opening a cover or gate only works on an unlocked phone, or via the "Open …" action after Face ID.
- `Core/` – `HAConnection` (WebSocket, auth, commands, subscriptions, reconnect), `HAStore` (entities – each one a separate
  `@Observable`, so only the affected card re-renders), formatting, MDI → SF Symbol icons.
- `Lovelace/` – actions (tap/hold/icon_tap, confirmation, navigate `#hash` → Bubble pop-up), visibility (screen / state /
  numeric_state / and / or), live Jinja templates (`render_template`).
- `Cards/` – native cards. Done: tile, heading, markdown (paragraph, heading, list, quote, table, `<small>`/`<b>`/`<br>`), entities, button, glance, gauge, history-graph, statistics-graph,
  conditional, stacks, grid, picture-entity (camera), weather-forecast, Bubble Card pop-up (sheet), auto-entities (template filter),
  mushroom (as tile, template, title, chips), mini-media-player, apexcharts (as history-graph),
  light / thermostat / humidifier (ring dial), alarm-panel (keypad if `code_format: number`), sensor (with graph),
  entity-filter, todo-list (`todo/item/list`), calendar (`calendar.get_events`), logbook, clock, iframe (non-persistent WKWebView,
  http/https only), map (MapKit), picture, picture-elements, plant-status, statistic, area (area, entity and device registries),
  all energy-* cards (`energy/get_prefs` + hourly / daily `change`; date-selection sets the dashboard's shared period,
  `DashboardContext.energy`), custom:button-card (without JS templates), custom:mini-graph-card, custom:layout-card.
  Unknown card → placeholder.
- Navigation: bottom bar with max. 5 items – the first 4 dashboards in the order (visible in the HA sidebar)
  + **Profile** (the other dashboards, connection, sign out). The last viewed dashboard opens.
  The order defaults to the HA sidebar's (frontend user data `sidebar`); it can be rearranged under **Profile → Dashboard order** –
  this is stored in the app only (UserDefaults `dashboard_order`), nothing changes in HA. New dashboards go to the end of the list.
- **Profile → Home Assistant settings** (admins only, `auth/current_user`): HA's `/config` in a web view (`Views/HASettingsView.swift`),
  signed in via the frontend's external auth (`?external_auth=1`): the page asks through the `getExternalAuth` message handler
  and gets only the short-lived access token (main frame, server origin only); the refresh token stays in the app and logging
  out on the page is refused. The external bus answers `config/get` with `hasSidebar: true` (no web sidebar / menu button,
  this page load only). In-memory website data per app run; links to other sites open in Safari.
- **Music** (if the Music Assistant integration is running and there are MA players): a native dashboard, in the MA panel's place
  in the order (`navigate` to the MA panel opens this too). `Core/MusicAssistant.swift`, `Core/MAClient.swift` + `Views/Music/`.
  - **MA API through HA ingress** (`MAClient`): `supervisor/ingress/info` → add-on ingress URL, `supervisor/ingress/session` → a fresh
    session, then `<ingress>/ws` with the session cookie – the same HA token, no new secret; works for non-admin users too as long as
    the MA panel isn't admin-only (`supervisor/api` would need an admin). This is where the quality comes from
    (`provider_mappings[].audio_format` → "FLAC 24/96", "OGG 320"), the recommendations (Tidal mixes etc., `music/browse
    <provider>://recommendations`) and hiding players in MA (`hide_player_in_ui`, entity ↔ `player_id` from the registry `unique_id`).
    If it isn't reachable, HA services are used (without quality and recommendations). No Spotify mixes: the Spotify API doesn't
    expose them (the generated lists – Discover Weekly, Daily Mix – aren't available on the Web API since Nov 2024; started via
    Spotify Connect, the Music tab shows and controls them).
  - Library home: recently played albums / playlists, favourite playlists / albums / radios / artists, the streaming recommendations,
    MA's own shelves (`music/recommendations/items`, provider `recommendations`: recent / most played / forgotten / random…, without
    the ones already on the home page), categories with a paged list (sorting, favourites only, filter) – `music_assistant.get_library`.
  - **Music settings** (gear at the top right, `Views/Music/MusicSettings.swift`):
    - Volume: every speaker (without MA group players) with one slider.
    - Sources: MA's `providers` music instances with their MA names ("Anna Spotify"), with a switch. Stored per phone
      (UserDefaults `music_hidden_sources`, the switched-off ones). The home page and the library show only the enabled ones (MA
      filters: `library_items` `provider` list, `recommendations/items` `providers`; streaming recommendations per provider); search
      always searches everything. If a library item is in both a disabled and an enabled source, it plays from the enabled one
      (`<instance>://<type>/<id>`). Source labels show the instance name.
    - Grouping with drag & drop: dragging a speaker onto another one's card → `media_player.join`, onto the "ungroup" bar → `unjoin`.
      Not tied to a brand: only speakers reporting HA's grouping feature take part, and a card only accepts one that MA's
      `can_group_with` list allows next to its leader (`players/all` is re-fetched on opening and after (un)join).
  - Groups: the leader is the first item of `group_members`; members aren't separate rows in the picker, the name is
    "Nappali + Konyha", with 3+ members "Nappali + 2". On the Now Playing sheet a group has one shared volume (scales all
    proportionally), expanded per speaker.
  - Search (`music_assistant.search`, 350 ms debounce): type chips, "Library only", results sectioned by type, recent searches.
  - Drill-down with `media_player/browse_media` (MA uri): artist → albums + tracks, album / playlist → track list
    (tap on a track = play the list from that track, `start_item`).
  - Item menu: Play now / Play next / Add to queue / Shuffle / Radio mode (`music_assistant.play_media`) on the selected player.
  - The selected speaker at the top (tap → picker). Mini player at the bottom; **Now Playing** sheet (with the actually streamed
    quality): progress + seek, shuffle / repeat, volume / mute, favourite (`*_favourite_current_song` button), "Play here" player
    picker, Up next (`music_assistant.get_queue`).
  - Debug: `HA_MUSIC_QUERY`, `HA_MUSIC_ITEM` (`type|uri|name`), `HA_MUSIC_NOWPLAYING` launch variables (DEBUG build only).
- `Views/` – dashboard (sections 12-column grid, max_columns, masonry), badges, header, more-info sheet
  (light brightness, climate target/mode/preset, select, number, lock, cover, media; 24-hour chart for sensors,
  measured + target temperature and heating periods over 24 hours for thermostats (`history` with attributes), a 48-hour logbook for
  everything except numeric sensors – `logbook/get_events`, who/what did it: a person by the `person.*` `user_id`,
  automation / script / scheduler name, otherwise "Manual / device").
  - Debug: `HA_MORE_INFO=<entity_id>` opens the entity's sheet at full height on launch (DEBUG build only).
- **Statistics** (`Views/StatisticsScreen.swift`): from the details ("Statistics ›") and by tapping a history-graph / statistics-graph /
  apexcharts card (unless the card has its own `tap_action`). 24 hours / 7 days / 30 days / 1 year, period stepping,
  toggleable chips for multiple entities, drag for a value bubble (stays inside the chart; for timelines the state +
  duration under the bar, for daily bars the day's value). Pinch to zoom (max ~1 hour / 6 hours / 1 day / 1 week visible),
  then scroll sideways – the screen's time charts move together; the "Zoom N× – full view" button resets it.
  - Measurement: raw history for 24 hours, above that long-term statistics (hour / day / week) with a mean line and min–max band.
  - Counter (`state_class: total(_increasing)`): `change` bars per hour / day / month.
  - Thermostat: measured + target + heating (only 24 hours / 7 days – needs detailed history), daily heating hours for 7 days.
  - On/off entity: timeline, daily on-time for 7 / 30 days; summary tiles (min / max / mean / total / switch-ons).
  - Debug: `HA_STATS=<id1,id2>|<day|week|month|year>` opens this on launch (DEBUG build only).

## Diagnostics, MetricKit, usage statistics
- **Log:** `Shared/Core/AppLog.swift` – `os.Logger`, subsystem `com.istvanmakary.homatic`, categories `connection`,
  `dashboard`, `actions`, `push`, `metrics`. Profile → Diagnostics shows this launch's lines and shares them as text;
  Console.app on a Mac shows them live. Hosts only – never tokens or full URLs.
- **MetricKit:** `Core/MetricReports.swift` – daily metrics + diagnostics (crashes, hangs…), the last 30 kept as JSON in
  Application Support/MetricKit, listed and shareable in Diagnostics. On by default; turning it off deletes them.
- **TelemetryDeck:** `Core/Telemetry.swift` – every signal goes through it (prefix `Homatic.`, plus `server: own|demo|none`).
  The App ID lives in the git-ignored **`HANative/Secrets.plist`** (copy `Secrets.example.plist`, key `TelemetryDeckAppID`);
  without it nothing is sent. On by default, off in Diagnostics. Debug / TestFlight signals are test data (SDK).
  Not in catalog / screenshot runs or tests. Only fixed names, buckets, card types, domains and error kinds – no entity ids,
  names, addresses, Wi-Fi names or server error texts. Signals:
  - `Onboarding.started / step / skipped / signIn (method login|token|demo, result) / homeLoaded / wifi / compatibility / completed`
  - `App.home` (once per launch), `App.deepLink`, `Connection.connected / dropped / signedOutByServer`
  - `Dashboard.loaded` (once per dashboard), `Dashboard.unsupportedCard` (once per type), `Dashboard.loadFailed`
  - `Feature.moreInfo / music / musicSearch / siriSettings / diagnostics`, `Action.failed`, `Push.enable / disable`, `Location.enable / disable`
  - `Settings.appearance / language / dashboardOrder / server / addCurrentWiFi / siriExposure / signOut / metricKit / telemetry`
  - `MetricKit.diagnostics / exits` (counts only)

## Demo server (`demo.homatic.app`)
A public mock Home Assistant for the App Store review and the website: the app connects to it exactly as to a real HA
(OAuth login page → WebSocket API → REST, Music Assistant through "ingress"), no app changes. Source: `../demo-server/`
(Cloudflare Worker + one SQLite-backed Durable Object, plain JS, no build step).
- **Login:** username `demo`, password `homatic-demo` (shown on the login page). Non-admin user "Demo User"
  (`person.demo_user`); every login gets its own signed refresh token, sign-out revokes only that one.
- **Shared house:** everyone sees the same English demo home live (Home / Energy / Climate dashboards with every natively
  supported card type, cameras, Music Assistant with a made-up library). Simulation tick every 30 s while someone is
  connected; reset to the seed every hour and 10 minutes after the last client left.
- **Abuse limits:** per-IP rate limits (login, API, sockets, service calls), 64 KB messages, 300 sockets, templates only
  substituted (never executed), nothing is proxied to a real service, push registration accepted but nothing is sent.
- **Local:** `cd demo-server && npx wrangler dev --ip 0.0.0.0` (`.dev.vars`: `DEMO_SECRET`, `DEV=1` enables
  `/debug/reset` and `/debug/tick`); in the app: local address `http://<mac-ip>:8787`.
- **Test:** `node demo-server/test/smoke.mjs [http://localhost:8787 | https://demo.homatic.app]` – login flow, every WS command
  the app sends, a service call seen by a second client, REST, MA ingress, pictures, refresh / revoke.
- **Deploy:** `npx wrangler deploy` (secret once: `npx wrangler secret put DEMO_SECRET`). Pictures:
  `swift demo-server/scripts/gen-assets.swift` (all generated, no third-party images).
- **App Store Connect → review notes:**
  > This app is a client for Home Assistant. A demo server is provided: on the "Connect your server" step tap
  > "Try the demo home" – the app connects to `https://demo.homatic.app` and signs in with the demo account
  > (username `demo`, password `homatic-demo`). The demo home is shared and resets every hour.
- **In the app:** onboarding server step → "Try the demo home" (`OnboardingServerStep.tryDemo`): remote address
  `https://demo.homatic.app`, and `HAAuth.demoLogin` posts the published demo account to the demo's login form itself
  (no browser; only ever to `DemoServer.url`). If that fails, the normal browser login opens, prefilled with the account.

## Catalog + screenshot diff (DEBUG only)
Every card × state can be browsed without a server, with deterministic data, plus snapshots of the real dashboards.
- **Mock backend** (`Core/MockBackend.swift`): when `HAConnection.mock` is set there's no socket – commands /
  subscriptions are answered locally (`subscribe_entities`, `lovelace/config`, history / statistics / logbook generated or
  recorded, `render_template` from a map or by simple `states()` / `state_attr()` / `is_state()` substitution, otherwise the
  raw template). `call_service` is logged and sends back a simple state change (toggle, brightness, lock, cover, volume…),
  so the cards' controls "work" in the catalog too.
- **Music cases** (`Gallery/MusicStories.swift`): home page (one speaker / a group, Anna Spotify only), search with account names,
  settings (single / 2 / 4-speaker group), Now Playing (1 / 2 / 4 speakers, expanded volumes) – with mock speakers and the
  MA API (`MockBackend.musicAssistant`; `join` / `unjoin` rearrange the groups in the mock too).
- **Cases** (`Gallery/Stories.swift`): per card type, with state variants (on / off / unavailable / unknown, long name,
  missing entity, visibility at 390 vs 1024 width…). New case: one `Story(...)` line in the right list.
- **Launch** (simulator, `SIMCTL_CHILD_*`, or Xcode scheme env):
  - `HA_GALLERY=1` – catalog: groups → case in dark + light mode, state switcher, service call log, config.
  - `HA_STORY=<id>` – one case full screen (`HA_SCHEME=light`, `HA_STORY_PAGE=n`); `HA_STORY=list` prints the ids.
  - `HA_FIXTURE=<name>` – the **whole app** (tabs, more-info, statistics) offline, with the snapshot.
  - `HA_NOW=<ISO time>` – a fixed "now" (charts, relative times); the screenshot script uses this.
- Xcode canvas: `Gallery/Previews.swift` – one `#Preview` per group.
- **Real snapshot:** `node scripts/fixture.mjs --name otthon-uj otthon-uj futes-dashboard` → `ios-app/fixtures/<name>.json`
  (read-only against HA: config, referenced states, evaluated templates, short history; without token / coordinates,
  user_id anonymized). The file is **not in the bundle**: the DEBUG code reads it from the source tree (simulator, preview) – it
  can't get into a release. It contains home state, don't share it. The "Dashboard: …" cases come from it.
- **Demo dashboard:** `ios-app/fixtures/demo.json` – hand-written, made-up data, every supported card in a Sections
  and a Masonry view. Not written by `fixture.mjs`: for a new card it has to be extended by hand so it shows up in the
  "Dashboard: Demo" cases too.
- **Screenshot diff:** `node scripts/stories.mjs [--device iphone|ipad] [--only <text>] [--no-build]` – Debug build,
  every case in dark and light (dashboards dark only, page by page), with a fixed time and status bar, then
  comparison: `ios-app/snapshots/<device>/{baseline,current,diff}` → OK / CHANGED / NEW summary, the diff image shows
  changed pixels in red, the area in a yellow frame. Accept: `node scripts/stories.mjs --accept [id…]`.
  Image comparison: `scripts/imgdiff.swift` (CoreGraphics, with a per-channel tolerance).
- **Mandatory before every App Store upload:** `node scripts/stories.mjs` (iPhone and `--device ipad`) → 0 CHANGED / FAILED.
  Review every CHANGED image in the `diff/` folder; accept only intended changes (`--accept <id…>`), fix the rest.
  Don't refresh the fixture in the meantime (new data = every dashboard image CHANGED, hiding the real bug): a fresh
  snapshot (`scripts/fixture.mjs`) is a separate step, followed by re-accepting the `dashboard-*` images.

## Unit tests (`HANativeTests`)
- Swift Testing, `@testable import HANative`, no external dependencies; the app is the host (Debug). The shared `HANative` scheme's
  test action pins the time (`HA_NOW=2026-12-01T09:41:00Z`, same as the stories), the time zone (Budapest) and the language (hu),
  and sets `HA_UNIT_TESTS`: then the app draws no UI and doesn't connect.
- Run: `xcodebuild test -project HANative.xcodeproj -scheme HANative -destination 'id=<udid>'` – on the dedicated
  "iPhone 17 Pro (unit tests)" simulator, so it doesn't clash with stories runs (the tests write to the App Group
  widget cache, the Keychain and the music settings, and restore them afterwards). Coverage: `-enableCodeCoverage YES`.
- Covered: the pure logic (`Shared/Core`, Siri / widget selection, Lovelace visibility and actions, dashboard order,
  markdown, card helpers, chart / energy / thermostat calculations, the Music Assistant model), and the cards' and screens'
  decisions via `HAStore(mock:)` + `MockBackend`: which service call goes out (`mock.calls`), spinner (`slow`),
  error snackbar (`toast`), state updates. The look is the screenshot catalog's job.
- Not covered: the real socket / OAuth / REST / MA-ingress networking (`HAConnection`, `HAAuth`, `HAQuickClient`, `MAClient`).
- New logic / card → tests in the same change (`HANativeTests/`, files join the target automatically).

## Widgets (`HomaticWidgets` extension)
- **Control Center / lock screen / Action button:** "Home Assistant device" (on/off), "Lock or cover/gate" (opening/
  unlocking on a locked phone asks for Face ID, `authenticationPolicy`), "Home Assistant scene" (button).
- **Home screen:** Switches (small 1, medium 4, large 8 entities; tap = toggle, lock/cover only on an unlocked
  phone), State (small/medium + lock screen: circular, rectangular, inline; tap → `homatic://entity/<id>` →
  more-info in the app).
- **States:** several entities in one widget (small 2, medium 4, large 8, lock screen rectangular 3 rows); in medium / large
  sizes each row links to its entity separately.
- **Live Activity:** more-info → "Follow in a Live Activity". No push: it only updates while the app is running.
- **Notifications:** Server settings → Notifications registers the phone in HA as a `mobile_app` device (`notify.mobile_app_homatic`). HA posts to the relay at `auth.homatic.app/push` (`auth-page/worker.js`), which forwards to APNs; the `HomaticNotifications` service extension adds camera / image attachments and buttons. Buttons fire `mobile_app_notification_action` like the Companion app.
- **Location:** Profile → Location reports the phone's position to the same `mobile_app` registration (registered without a push token if notifications are off) via `update_location`, so HA keeps a `device_tracker.<device>` and works out zones itself – assign it to a person. `LocationTracker` watches up to 20 HA zones (`CLMonitor`, home first, then nearest) plus significant location changes; iOS wakes or relaunches the app for those with "Always" permission. No `location` background mode, no continuous GPS. Zone enter sends the fix if it agrees, else the zone centre (like the Companion app).
- The entity is picked when editing the widget, from the same list you enabled for Siri (Profile → Siri, Widgets
  & Shortcuts; `SiriExposure`, App Group). If you turn it off later, the widget shows "Not turned on" and doesn't switch.
- Shared code: `Shared/` (member of both targets). App Group `group.com.istvanmakary.homatic`: addresses (UserDefaults suite),
  `siri-catalog.json`, `widget-states.json` (last state of the entities on widgets). Token: shared Keychain group
  `<team>.com.istvanmakary.homatic.shared`; the app moves the old item and the old UserDefaults addresses over on first launch.
- The widget uses REST only (`HAQuickClient`, local → remote), refreshes every 20 minutes, and on errors draws from the cache
  (offline indicator). While the app runs, it writes the socket's changes to the cache at most once a minute and has the widgets
  redrawn (`Core/WidgetSync.swift`).
- Version: `CURRENT_PROJECT_VERSION` / `MARKETING_VERSION` are set in the extension target too, the two must match.

## Missing / ideas
card_mod CSS (intentionally not supported), scheduler-card: creating and deleting schedules (the community plugin `scheduler` lists, toggles and edits existing ones through the `scheduler` integration profile), tile `features`, live camera view (currently a still every 10 s),
offline cache of the last state (in the app; the widgets already have one), Live Activity push updates (APNs), clearing notifications from HA (`clear_notification`).
