#if DEBUG
import SwiftUI

/// Catalog cases for community plugins, on the signed fixture registries (`fixtures/plugins/registry/<scenario>`,
/// the test vectors from homatic-plugins): the hello plugin installed, the Install offer, failures, revocation,
/// the consent sheet and Settings → Community extensions.
@MainActor
enum PluginStories {
    static var all: [Story] { cards + primitives + screens }

    static let helloConfig: JSON = ["type": "custom:homatic-hello-card", "name": "Homatic",
                                    "sensor": "sensor.nappali_homerseklet", "light": "light.nappali"]
    static let helloStates: [String: JSON] = ["sensor.nappali_homerseklet": Stories.temp("21.46"), "light.nappali": Stories.lightOn]

    static func plugin(_ title: String, _ config: JSON, states: [String: JSON] = helloStates,
                       variants: [(String, [String: JSON])]? = nil, _ p: PluginStory) -> Story {
        var s = Story("Közösségi bővítmény", title, config, variants: variants ?? [("alap", states)])
        s.kind = .plugin(p)
        return s
    }

    static let cards: [Story] = [
        plugin("Hello kártya", helloConfig, variants: [
            ("lámpa be", helloStates),
            ("lámpa ki", ["sensor.nappali_homerseklet": Stories.temp("21.46"), "light.nappali": Stories.lightOff]),
            ("nem elérhető", ["sensor.nappali_homerseklet": Stories.unavailable, "light.nappali": Stories.unavailable]),
        ], PluginStory { _, store in await store.plugins.preinstall(["hello"]) }),
        plugin("Telepítés gomb", helloConfig, PluginStory { _, store in await store.plugins.refresh(force: true) }),
        plugin("Sérült csomag", helloConfig, PluginStory(registry: "tampered-artifact") { _, store in
            await store.plugins.refresh(force: true)
            if case .available(let e) = store.plugins.status(forCardType: "custom:homatic-hello-card") {
                try? await store.plugins.install(e, silent: false)
            }
        }),
        plugin("Visszavonva", helloConfig, PluginStory { mock, store in
            await store.plugins.preinstall(["hello"])
            mock.pluginRegistry = MockBackend.pluginRegistry("revoked")
            await store.plugins.refresh(force: true)
        }),
        plugin("Lejárt lista", helloConfig, PluginStory(registry: "expired") { _, store in await store.plugins.refresh(force: true) }),
        plugin("Konfigurációs hiba", ["type": "custom:story-broken-card"], PluginStory { _, store in
            _ = store.plugins.runForTests(manifest: manifest("story-broken"),
                                          bundle: bundle("throw new Error('Set \\\"entity\\\" in the card config.');"))
        }),
        plugin("Lefagyott bővítmény", ["type": "custom:story-hang-card"], PluginStory { _, store in
            _ = store.plugins.runForTests(manifest: manifest("story-hang"), bundle: bundle("for (;;) {}"))
        }),
        plugin("Ismeretlen kártya", ["type": "custom:nincs-ilyen-kartya"], PluginStory { _, store in await store.plugins.refresh(force: true) }),
    ]

    // MARK: - SDK 0.2 primitives and host capabilities (one story-plugin each)

    /// Lets the story's cameras stream (the mock's "LIVE" frame).
    static func live(_ s: Story) -> Story {
        var s = s
        s.liveCameras = ["camera.bejarat"]
        return s
    }

    static func story(_ title: String, _ id: String, config: [String: JSON] = [:], states: [String: JSON] = helloStates,
                      variants: [(String, [String: JSON])]? = nil, perms: JSON = ["entities": ["fromConfig": true]],
                      configJSON: JSON? = nil, rowTypes: [String] = [], featureTypes: [String] = [], bare: Bool = false,
                      _ body: String) -> Story {
        var c = config
        c["type"] = .string("custom:\(id)-card")
        return plugin(title, configJSON ?? .object(c), states: states, variants: variants, PluginStory { _, store in
            var m = manifest(id)
            if case .object(var o) = m {
                o["permissions"] = perms
                if !rowTypes.isEmpty { o["rowTypes"] = .array(rowTypes.map(JSON.string)) }
                if !featureTypes.isEmpty { o["featureTypes"] = .array(featureTypes.map(JSON.string)) }
                if bare { o["cardChrome"] = "none" }
                m = .object(o)
            }
            _ = store.plugins.runForTests(manifest: m, bundle: bundle(body))
        })
    }

    static let weatherState = st("partlycloudy", ["friendly_name": "Otthon", "temperature": 7.5])
    static let calendarState = st("off", ["friendly_name": "Család"])

    static let primitives: [Story] = [
        story("Elrendezés és stílus", "story-layout", """
            var T = sdk.Text, I = sdk.Icon;
            return h(sdk.VStack, { spacing: 10, fillWidth: true },
              h(sdk.ZStack, { align: 'topLeading', height: 64, fillWidth: true, background: '#3366ff', backgroundOpacity: 0.25, cornerRadius: 12 },
                h(T, { size: 34, weight: 'bold', monospacedDigit: true, padding: 8 }, '21:45'),
                h(I, { name: 'mdi:weather-night', size: 28, color: 'accent', offsetX: 220, offsetY: 16 })),
              h(sdk.HStack, { spacing: 8 },
                h(I, { name: 'phu:bulb-group', size: 22, color: 'warning' }),
                h(I, { name: 'fapro:unknown-glyph', size: 22 }),
                h(T, { alignment: 'trailing', fillWidth: true, borderColor: 'error', borderWidth: 2, cornerRadius: 8, padding: 6 }, 'Jobbra igazítva')),
              h(sdk.ScrollView, { axis: 'horizontal', spacing: 8 },
                ['Nappali', 'Konyha', 'Háló', 'Fürdő', 'Dolgozó', 'Kert'].map(function (n) {
                  return h(T, { key: n, padding: 8, background: 'accent', cornerRadius: 10 }, n);
                })));
            """),
        story("Vezérlők", "story-controls", config: ["entity": "input_boolean.tiltas"],
              variants: [("alap", ["input_boolean.tiltas": st("off")]), ("tiltva", ["input_boolean.tiltas": st("on")])], """
            var dis = sdk.useEntity(sdk.useConfig().entity).state === 'on';
            var s = { disabled: dis };
            return h(sdk.VStack, { spacing: 12, fillWidth: true },
              h(sdk.Slider, Object.assign({ value: 0.6, onChange: function () {}, onEnd: function () {} }, s)),
              h(sdk.Slider, Object.assign({ value: 200, min: 0, max: 360, trackStyle: 'hue', thickness: 14, onChange: function () {} }, s)),
              h(sdk.Slider, Object.assign({ value: 3000, min: 2000, max: 6500, step: 100, trackStyle: 'colorTemperature', thickness: 14 }, s)),
              h(sdk.Picker, Object.assign({ value: 'heat', style: 'segmented', onChange: function () {},
                options: [{ value: 'off', label: 'Ki' }, { value: 'heat', label: 'Fűtés' }, { value: 'auto', label: 'Auto' }] }, s)),
              h(sdk.HStack, { spacing: 8 },
                h(sdk.DatePicker, Object.assign({ mode: 'time', value: '06:30', onChange: function () {} }, s)),
                h(sdk.Picker, Object.assign({ value: 'b', onChange: function () {},
                  options: [{ value: 'a', label: 'Csendes' }, { value: 'b', label: 'Normál', icon: 'mdi:fan' }] }, s))),
              h(sdk.TextField, Object.assign({ value: '', placeholder: 'Riasztó kód', keyboard: 'pin', onSubmit: function () {} }, s)),
              h(sdk.Swipe, Object.assign({ onSwipe: function () {}, onPress: function () {}, accessibilityLabel: 'Touchpad', height: 70,
                  fillWidth: true, background: 'secondary', cornerRadius: 14 }, s),
                h(sdk.Text, { style: 'caption', padding: 8 }, 'Húzd vagy koppints')),
              h(sdk.Pressable, Object.assign({ onTapLocation: function () {}, onLongPress: function () {}, accessibilityLabel: 'Alaprajz' }, s),
                h(sdk.Text, { padding: 8, borderColor: 'accent', borderWidth: 1, cornerRadius: 8 }, 'Koppintható terület')));
            """),
        story("Grafika", "story-graphics", """
            var ring = sdk.arcPath(50, 50, 40, -120, 120);
            var y = Array.from({ length: 48 }, function (_, i) { return Math.round(20 + 4 * Math.sin(i / 6)) + (i === 20 ? null : 0); });
            y[20] = null;
            var bars = Array.from({ length: 12 }, function (_, i) { return (i * 7) % 10 + 1; });
            return h(sdk.VStack, { spacing: 12, fillWidth: true },
              h(sdk.HStack, { spacing: 12 },
                h(sdk.Progress, { kind: 'circular', value: 0.72, color: 'success', thickness: 6, width: 56, height: 56 }),
                h(sdk.Path, { d: ring, viewBox: '0 0 100 100', stroke: 'accent', strokeWidth: 8, lineCap: 'round', trimEnd: 0.65, width: 70, height: 70 }),
                h(sdk.Path, { d: 'M5 50 C 30 5, 70 95, 95 50', viewBox: '0 0 100 100', stroke: 'warning', strokeWidth: 3, dash: [6, 4], width: 90, height: 60 })),
              h(sdk.Progress, { value: 0.45, thickness: 10, segments: [{ from: 0, to: 0.6, color: 'success' }, { from: 0.6, to: 0.85, color: 'warning' }, { from: 0.85, to: 1, color: 'error' }] }),
              h(sdk.Chart, { series: [{ y: y, name: 'Hőmérséklet' }, { y: y.map(function (v) { return v === null ? null : v - 3; }), kind: 'step', color: '#ff8800' }],
                thresholds: [{ value: 22, color: 'error', label: 'cél' }], smooth: true, height: 130 }),
              h(sdk.Chart, { kind: 'bar', series: [{ y: bars, color: 'accent' }], axes: 'x', height: 90 }),
              h(sdk.Chart, { kind: 'heatStrip', series: [{ y: bars.map(function (v) { return v / 10; }) }],
                thresholds: [{ value: 0, color: 'success' }, { value: 0.5, color: 'warning' }, { value: 0.8, color: 'error' }], height: 24 }));
            """),
        story("Adat hookok", "story-data", config: ["entity": "sensor.nappali_homerseklet", "weather": "weather.otthon", "calendar": "calendar.csalad"],
              states: ["sensor.nappali_homerseklet": Stories.temp("21.46"), "weather.otthon": weatherState, "calendar.csalad": calendarState],
              perms: ["entities": ["fromConfig": true, "configKeys": ["entity", "weather", "calendar"], "sensitiveDomains": ["calendar"]], "history": true], """
            var c = sdk.useConfig();
            var hist = sdk.useHistory(c.entity, { start: Date.parse('2026-12-01T00:00:00Z'), end: Date.parse('2026-12-01T09:00:00Z'), maxPoints: 120 });
            var fc = sdk.useForecast(c.weather, 'daily');
            var cal = sdk.useCalendarEvents(c.calendar, { days: 7 });
            var pts = hist.data ? hist.data[c.entity] : [];
            return h(sdk.VStack, { spacing: 10, fillWidth: true },
              h(sdk.Chart, { kind: 'area', xKind: 'time', series: [{ x: pts.map(function (p) { return p.t; }), y: pts.map(function (p) { return p.v === undefined ? null : p.v; }) }], height: 110 }),
              h(sdk.HStack, { spacing: 10 }, (fc.forecast || []).slice(0, 5).map(function (f, i) {
                return h(sdk.VStack, { key: i, align: 'center', spacing: 2 },
                  h(sdk.Icon, { name: 'mdi:weather-' + (f.condition === 'partlycloudy' ? 'partly-cloudy' : f.condition), size: 18 }),
                  h(sdk.Text, { style: 'caption', monospacedDigit: true }, Math.round(f.temperature) + '°'));
              })),
              (cal.data || []).slice(0, 3).map(function (e, i) {
                return h(sdk.Text, { key: 'e' + i, style: 'caption', lineLimit: 1 }, (e.allDay ? 'Egész nap' : e.start.slice(11, 16)) + ' · ' + e.summary);
              }),
              (hist.error || cal.error || fc.error) ? h(sdk.Text, { color: 'error' }, 'Hiba') : null);
            """),
        story("Beágyazott kártya", "story-child", config: ["cards": [["type": "tile", "entity": "light.nappali"]]], """
            return h(sdk.VStack, { spacing: 8 }, h(sdk.Text, { style: 'headline' }, 'Saját konfigból'), h(sdk.ChildCard, { configPath: 'cards[0]' }),
              h(sdk.ChildCard, { configPath: 'cards[5]' }));
            """),
        story("Lapozó", "story-pager", config: ["entity": "input_boolean.tiltas"],
              variants: [("alap", ["input_boolean.tiltas": st("off")]), ("tiltva", ["input_boolean.tiltas": st("on")])], """
            var dis = sdk.useEntity(sdk.useConfig().entity).state === 'on';
            var a = R.useState(1), b = R.useState(0), c = R.useState(0), d = R.useState(0);
            function page(n, i) {
              return h(sdk.VStack, { key: n, fillWidth: true, height: 50 + (i % 2) * 30, padding: 10, cornerRadius: 12,
                background: ['accent', 'success', 'warning', 'error'][i % 4], backgroundOpacity: 0.3 }, h(sdk.Text, { style: 'headline' }, n));
            }
            var names = ['Nappali', 'Konyha', 'Háló', 'Fürdő'];
            function pager(st, extra) {
              return h(sdk.Pager, Object.assign({ index: st[0], onIndexChange: function (e) { st[1](e.index); }, fillWidth: true, disabled: dis }, extra),
                names.map(page));
            }
            return h(sdk.VStack, { spacing: 12, fillWidth: true },
              h(sdk.Text, { style: 'caption' }, 'Egy oldal, a 2. oldalon'), pager(a, {}),
              h(sdk.Text, { style: 'caption' }, 'Körhinta: 2 oldal, 8 pt köz'), pager(b, { pagesVisible: 2, spacing: 8 }),
              h(sdk.Text, { style: 'caption' }, 'Függőleges'), pager(c, { axis: 'vertical' }),
              h(sdk.Text, { style: 'caption' }, 'Körbeér (loop)'), pager(d, { loop: true }));
            """),
        story("Lapozó keret nélkül", "story-bare", config: ["cards": [["type": "tile", "entity": "light.nappali"], ["type": "tile", "entity": "sensor.nappali_homerseklet"]]],
              bare: true, """
            var i = R.useState(0);
            return h(sdk.ZStack, { align: 'bottom', fillWidth: true },
              h(sdk.Pager, { index: i[0], onIndexChange: function (e) { i[1](e.index); }, fillWidth: true },
                h(sdk.ChildCard, { configPath: 'cards[0]', fillWidth: true }), h(sdk.ChildCard, { configPath: 'cards[1]', fillWidth: true })),
              h(sdk.HStack, { spacing: 6, padding: 6 }, [0, 1].map(function (k) {
                return h(sdk.VStack, { key: k, width: 8, height: 8, cornerRadius: 4, background: k === i[0] ? 'accent' : 'secondary', backgroundOpacity: k === i[0] ? 1 : 0.4 });
              })));
            """),
        story("Kitöltő csúszka", "story-fill", config: ["entity": "input_boolean.tiltas"],
              variants: [("alap", ["input_boolean.tiltas": st("off")]), ("tiltva", ["input_boolean.tiltas": st("on")])], """
            var dis = sdk.useEntity(sdk.useConfig().entity).state === 'on';
            return h(sdk.HStack, { spacing: 12, fillWidth: true, align: 'bottom' },
              h(sdk.VStack, { spacing: 10, fillWidth: true },
                h(sdk.Slider, { value: 0.35, thumb: false, disabled: dis, onChange: function () {} }),
                h(sdk.Slider, { value: 0.7, thumb: false, thickness: 44, color: 'warning', disabled: dis, onChange: function () {} }),
                h(sdk.Slider, { value: 3000, min: 2000, max: 6500, thumb: false, thickness: 44, trackStyle: 'colorTemperature', disabled: dis })),
              h(sdk.Slider, { value: 0.6, thumb: false, orientation: 'vertical', thickness: 72, height: 150, color: 'accent', disabled: dis,
                onChange: function () {} }));
            """),
        story("Beágyazott sor", "story-childrow", config: ["entities": ["light.nappali", ["entity": "sensor.nappali_homerseklet", "name": "Hőmérséklet"],
                                                                        ["type": "custom:story-childrow-row", "label": "Plugin sor"]],
                                                           "states": ["Not home": ["entity": "light.nappali", "name": "Idézett kulcs"]]],
              rowTypes: ["custom:story-childrow-row"], """
            var c = sdk.useConfig();
            if (c.type === 'custom:story-childrow-row') return h(sdk.HStack, { spacing: 8 }, h(sdk.Icon, { name: 'mdi:puzzle', color: 'accent' }), h(sdk.Text, null, c.label));
            return h(sdk.VStack, { spacing: 4, fillWidth: true }, h(sdk.Text, { style: 'headline' }, 'Sorok a saját konfigból'),
              h(sdk.ChildCard, { configPath: 'entities[0]', as: 'row' }), h(sdk.ChildCard, { configPath: 'entities[1]', as: 'row' }),
              h(sdk.ChildCard, { configPath: 'entities[2]', as: 'row' }), h(sdk.ChildCard, { configPath: 'states["Not home"]', as: 'row' }),
              h(sdk.ChildCard, { configPath: 'entities[9]', as: 'row' }));
            """),
        story("Tárcsa húzással", "story-dial", """
            var v = R.useState(0.62), set = v[1], val = v[0];
            var onDrag = function (p) {
              var a = Math.atan2(p.y - 0.5, p.x - 0.5) * 180 / Math.PI + 90;
              if (a > 180) a -= 360;
              set(Math.max(0, Math.min(1, (a + 135) / 270)));
            };
            return h(sdk.HStack, { spacing: 16 },
              h(sdk.Pressable, { onDragLocation: onDrag, onPressStart: function () {}, onPressEnd: function () {}, accessibilityLabel: 'Tárcsa',
                  width: 120, height: 120 },
                h(sdk.ZStack, { width: 120, height: 120 },
                  h(sdk.Path, { d: sdk.arcPath(50, 50, 42, -135, 135), viewBox: '0 0 100 100', stroke: 'secondary', strokeWidth: 10, lineCap: 'round', width: 120, height: 120 }),
                  h(sdk.Path, { d: sdk.arcPath(50, 50, 42, -135, 135), viewBox: '0 0 100 100', stroke: 'accent', strokeWidth: 10, lineCap: 'round', trimEnd: val, width: 120, height: 120 }),
                  h(sdk.Text, { size: 24, weight: 'bold', monospacedDigit: true }, Math.round(val * 100) + '%'))),
              h(sdk.Text, { style: 'caption', color: 'secondary' }, 'Húzd körbe'));
            """),
        story("Sablon a konfigból", "story-template", config: ["entity": "sensor.nappali_homerseklet",
                                                            "secondary": "{{ states('sensor.nappali_homerseklet') }} °C bent",
                                                            "plain": "Sima szöveg", "users": ["Demo", "Anna"]],
              perms: ["entities": ["fromConfig": true], "templates": true], """
            var a = sdk.useTemplate('secondary'), b = sdk.useTemplate('plain'), c = sdk.useTemplate('nincs'), u = sdk.useUserMatch('users');
            var f = function (t) { return t.error ? t.error.code : t.result === undefined ? '…' : t.result; };
            return h(sdk.VStack, { spacing: 4, fillWidth: true },
              h(sdk.Text, { style: 'headline' }, f(a)), h(sdk.Text, null, f(b)), h(sdk.Text, { color: 'error' }, f(c)),
              h(sdk.Text, { style: 'caption' }, u.data ? 'Felhasználó: ' + u.data.match + (u.data.isAdmin ? ' (admin)' : '') : '…'));
            """),
        story("Kép", "story-image", """
            return h(sdk.VStack, { spacing: 6 }, h(sdk.Image, { path: '/local/kert.jpg', contentMode: 'fill', height: 120, fillWidth: true, cornerRadius: 12 }),
              h(sdk.Image, { entity: 'camera.nincs_engedely', height: 40, width: 70 }));
            """),
        live(story("Élő kamera", "story-live", config: ["entity": "camera.bejarat"], states: helloStates.merging(["camera.bejarat": Stories.camera]) { $1 },
                   perms: ["entities": ["fromConfig": true, "sensitiveDomains": ["camera"]]], """
            return h(sdk.ZStack, { align: 'bottomLeading' },
              h(sdk.Image, { entity: sdk.useConfig().entity, live: true, contentMode: 'fill', fillWidth: true, height: 190, cornerRadius: 12, background: '#000000', backgroundOpacity: 1 }),
              h(sdk.Text, { size: 12, weight: 'semibold', color: '#ffffff', padding: 8 }, 'Bejárat'));
            """)),
        story("Radartérkép", "story-radar", states: helloStates.merging(["zone.home": st("0", ["friendly_name": "Otthon", "latitude": 47.4979, "longitude": 19.0402])]) { $1 },
              perms: ["entities": ["fromConfig": true], "weatherRadar": true], """
            return h(sdk.RadarMap, { zoom: 8, homeMarker: true, showZoom: true, showRecenter: true, showRange: true, fillWidth: true, height: 260, cornerRadius: 12,
              markers: [{ latitude: 47.53, longitude: 19.2, icon: 'mdi:car', color: 'warning', label: 'Autó' }] });
            """),
        story("Radartérkép – nincs engedély", "story-noradar", """
            return h(sdk.RadarMap, { latitude: 47.5, longitude: 19.04, fillWidth: true, height: 120, cornerRadius: 12 });
            """),
        story("Entitássor és csempe funkció", "story-mount", configJSON: ["type": "vertical-stack", "cards": [
            ["type": "entities", "title": "Sorok", "entities": ["light.nappali", ["type": "custom:story-row", "label": "Plugin sor"]]],
            ["type": "tile", "entity": "light.nappali", "features": [["type": "custom:story-feature"]]],
        ]], rowTypes: ["custom:story-row"], featureTypes: ["custom:story-feature"], """
            var c = sdk.useConfig(), e = sdk.useEntity(c.entity);
            return c.type === 'custom:story-row'
              ? h(sdk.HStack, { spacing: 8 }, h(sdk.Icon, { name: 'mdi:puzzle', color: 'accent' }), h(sdk.Text, null, c.label))
              : h(sdk.Progress, { value: (e.attributes.brightness || 0) / 255, color: 'on', thickness: 8 });
            """),
    ]

    /// A consent request for permissions the signed fixtures don't have (history, domains, calendar, SDK 0.2 profiles).
    static func consentPreview(_ store: HAStore) {
        let entry: JSON = ["id": "story-sdk02", "version": "1.0.0", "name": "Otthon áttekintés", "description": "Story plugin",
                           "author": ["name": "Homatic"], "license": "MIT", "source": "https://homatic.app",
                           "cardTypes": ["custom:story-sdk02-card"], "sdk": "^0.2.0",
                           "path": "plugins/story-sdk02/1.0.0/plugin.tgz", "sha256": .string(String(repeating: "a", count: 64)), "size": 1,
                           "kid": "story", "sig": "story",
                           "permissions": ["entities": ["fromConfig": true, "sensitiveDomains": ["calendar"],
                                                        "domains": [["domain": "sensor", "deviceClass": "temperature"]]],
                                           "history": true, "services": ["alarmo.arm"], "integrations": ["alarmo"]]]
        guard let e = RegistryEntry(entry) else { return }
        store.plugins.consent = PluginHost.ConsentRequest(entry: e, kind: .install,
                                                          cards: [["type": "custom:story-sdk02-card", "entity": "sensor.nappali_homerseklet"]])
    }

    /// The `templates` consent line (SDK 0.2.1) next to the entities it reads.
    static func templateConsentPreview(_ store: HAStore) {
        let entry: JSON = ["id": "story-tpl", "version": "1.0.0", "name": "Sablon sor", "description": "Story plugin",
                           "author": ["name": "Homatic"], "license": "MIT", "source": "https://homatic.app",
                           "cardTypes": ["custom:story-tpl-card"], "sdk": "^0.2.0",
                           "path": "plugins/story-tpl/1.0.0/plugin.tgz", "sha256": .string(String(repeating: "a", count: 64)), "size": 1,
                           "kid": "story", "sig": "story",
                           "permissions": ["entities": ["fromConfig": true], "templates": true, "services": ["light.toggle"]]]
        guard let e = RegistryEntry(entry) else { return }
        store.plugins.consent = PluginHost.ConsentRequest(entry: e, kind: .install,
                                                          cards: [["type": "custom:story-tpl-card", "entity": "light.nappali",
                                                                   "secondary": "{{ states('sensor.nappali_homerseklet') }} °C"]])
    }

    /// The `entities.prefixes` (SDK 0.2.3) and `entities.devices` (SDK 0.2.4) consent lines.
    static func deviceConsentPreview(_ store: HAStore) {
        let entry: JSON = ["id": "story-dev", "version": "1.0.0", "name": "Nyomtató", "description": "Story plugin",
                           "author": ["name": "Homatic"], "license": "MIT", "source": "https://homatic.app",
                           "cardTypes": ["custom:story-dev-card"], "sdk": "^0.2.4",
                           "path": "plugins/story-dev/1.0.0/plugin.tgz", "sha256": .string(String(repeating: "a", count: 64)), "size": 1,
                           "kid": "story", "sig": "story",
                           "permissions": ["entities": ["prefixes": ["keys": ["prefix"], "domains": ["sensor", "switch"]],
                                                        "devices": ["keys": ["printer"], "domains": ["sensor", "button", "image"]]],
                                           "services": ["button.press", "bambu_lab.skip_objects"]]]
        guard let e = RegistryEntry(entry) else { return }
        store.plugins.consent = PluginHost.ConsentRequest(entry: e, kind: .install,
                                                          cards: [["type": "custom:story-dev-card", "prefix": "nappali", "printer": "printer-device"]])
    }

    static let screens: [Story] = [
        plugin("Hozzájárulás – eszköz és előtag", ["type": "custom:story-dev-card", "prefix": "nappali"],
               PluginStory(screen: .consent) { _, store in deviceConsentPreview(store) }),
        plugin("Hozzájárulás – sablonok", ["type": "custom:story-tpl-card", "entity": "light.nappali"],
               PluginStory(screen: .consent) { _, store in templateConsentPreview(store) }),
        plugin("Hozzájárulás – SDK 0.2 jogok", ["type": "custom:story-sdk02-card", "entity": "sensor.nappali_homerseklet"],
               PluginStory(screen: .consent) { _, store in consentPreview(store) }),
        plugin("Hozzájárulás – új", helloConfig, PluginStory(screen: .consent) { _, store in
            await store.plugins.refresh(force: true)
            store.plugins.detect(config: ["views": [["cards": [helloConfig]]]])
        }),
        plugin("Hozzájárulás – bővülő frissítés", helloConfig, PluginStory(screen: .consent) { mock, store in
            await store.plugins.preinstall(["hello"])
            mock.pluginRegistry = MockBackend.pluginRegistry("update")
            await store.plugins.refresh(force: true)
            store.plugins.detect(config: ["views": [["cards": [helloConfig]]]])
        }),
        plugin("Telepítés felugróban", popupConfig, PluginStory(screen: .popup("#utemezes")) { _, store in
            await store.plugins.refresh(force: true)
            // The pop-up is up by now; the placeholder's Install button asks for consent over it.
            try? await Task.sleep(nanoseconds: 700_000_000)
            if case .available(let e) = store.plugins.status(forCardType: "custom:homatic-hello-card") {
                store.plugins.requestConsent(for: e, cards: [helloConfig])
            }
        }),
        plugin("Beállítások – üres", helloConfig, PluginStory(screen: .settings, height: 420)),
        plugin("Beállítások – telepítve", helloConfig, PluginStory(screen: .settings, height: 420) { _, store in
            await store.plugins.preinstall(["hello"])
        }),
    ]

    /// A Bubble Card pop-up holding a plugin card (as on the Fűtés dashboard: scheduler-card in `#utemezes`).
    static let popupConfig: JSON = ["type": "vertical-stack", "cards": [
        ["type": "custom:bubble-card", "card_type": "pop-up", "hash": "#utemezes", "name": "Ütemezés", "cards": [helloConfig]],
    ]]

    // MARK: - Unsigned story plugins (DEBUG `runForTests`)

    static func manifest(_ id: String) -> JSON {
        ["id": .string(id), "name": .string(id), "version": "1.0.0", "description": "Story plugin", "author": ["name": "Homatic"],
         "license": "MIT", "source": "https://homatic.app", "cardTypes": .array([.string("custom:\(id)-card")]), "sdk": "^0.2.0",
         "permissions": ["entities": ["fromConfig": true]]]
    }

    static func bundle(_ body: String) -> String {
        """
        (function () {
          var h = __homatic.modules["react"].createElement;
          var R = __homatic.modules["react"];
          var sdk = __homatic.modules["@homatic/sdk"];
          __homatic.define(function Card() { \(body) });
        })();
        """
    }
}

/// The consent sheet (as the dashboard presents it) or Settings → Community extensions, on the story's store.
struct PluginStoryScreen: View {
    let story: PluginStory
    @Environment(HAStore.self) private var store

    var body: some View {
        switch story.screen {
        case .consent:
            if let r = store.plugins.consent {
                PluginConsentSheet(request: r, preview: true)
            } else {
                ProgressView()
            }
        case .settings:
            NavigationStack { CommunityExtensionsView() }
        case .popup(let hash):
            PluginPopupStoryScreen(hash: hash)
        case .card:
            EmptyView()
        }
    }
}

/// The dashboard behind a pop-up: opens it on appear (`StoryHost` presents it like `DashboardScreen` does).
private struct PluginPopupStoryScreen: View {
    let hash: String
    @Environment(DashboardContext.self) private var ctx

    var body: some View {
        Color.clear.onAppear { ctx.presentedPopup = hash }
    }
}
#endif
