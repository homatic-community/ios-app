import SwiftUI

/// Native "more-info": domain-specific controls + attributes.
struct MoreInfoSheet: View {
    let entityID: String
    /// The card's `icon`, if any.
    var icon: String?
    /// A camera opens as just the picture, edge to edge (an iPad held sideways: presented full screen).
    var fullScreen = false
    @Environment(HAStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var logbook = LogbookModel()
    @State private var forecast = ForecastModel()
    @State private var forecastType: String?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var activities: LiveActivities { .shared }

    var body: some View {
        let e = store.entity(entityID)
        if e.domain == "camera" && (fullScreen || verticalSizeClass == .compact) {
            // Phone turned sideways / iPad held sideways: just the picture, edge to edge, and a close button.
            // The button inside the safe area, the picture under it edge to edge.
            ZStack(alignment: .topTrailing) {
                Color.black
                    .overlay { CameraFeed(entityID: e.id, contain: true, live: true) }
                    .ignoresSafeArea()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.title3.weight(.semibold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44).background(.black.opacity(0.45), in: Circle())
                }
                .accessibilityLabel("Close")
                .padding(16)
            }
            .statusBarHidden()
                .persistentSystemOverlays(.hidden)
        } else {
            details(e)
        }
    }

    private func details(_ e: EntityModel) -> some View {
        NavigationStack {
            List {
                Section {
                    if e.domain == "camera" {
                        VStack(spacing: 8) {
                            Color.black
                                .aspectRatio(16 / 9, contentMode: .fit)
                                .overlay { CameraFeed(entityID: e.id, contain: true, live: true) }
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            Label("Turn the phone for full screen", systemImage: "rectangle.landscape.rotate")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .listRowBackground(Color.clear)
                    } else if e.domain == "weather" {
                        WeatherMoreInfoHeader(entity: e, today: forecastType == "hourly" ? nil : forecast.items.first)
                            .listRowBackground(Color.clear)
                    } else {
                        VStack(spacing: 10) {
                            EntityIcon(symbol: Icons.symbol(mdi: icon, entity: e),
                                       color: Format.stateColor(e) ?? .secondary, size: 64, filled: Format.isActive(e))
                            Text(Format.tileSecondary(e)).font(.title2.weight(.semibold)).contentTransition(.numericText())
                            Text("Last changed: \(Format.relative(e.lastChanged))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                    }
                }
                controls(e)
                if e.domain == "weather" {
                    WeatherMoreInfoSections(entity: e, forecast: forecast, type: Binding(
                        get: { forecastType ?? WeatherCard.forecastType([:], entity: e) }, set: { forecastType = $0 }))
                    Section {
                        if let a = e.attributes["attribution"]?.string { LabeledContent("Source", value: a) }
                        LabeledContent("Entity", value: e.id)
                    }
                } else {
                    standardSections(e)
                }
            }
            .actionPending(e.id, store: store)
            .navigationTitle(e.name)
            .navigationBarTitleDisplayMode(.inline)
            // Reload on every new state (and reconnect) so the newest change shows up at the top.
            .task(id: "\(e.lastChanged.timeIntervalSince1970)|\(store.epoch)") {
                guard showsLogbook(e), e.domain != "weather" else { return }
                await logbook.load(store, entityID: e.id, hours: 48)
            }
            .task(id: "\(store.epoch)|\(forecastType ?? "")|\(e.isUnavailable)") {
                guard e.domain == "weather", !e.isUnavailable else { return }
                await forecast.subscribe(entity: e.id, type: forecastType ?? WeatherCard.forecastType([:], entity: e), store: store)
            }
            .onDisappear { forecast.cancel(store: store) }
        }
    }

    @ViewBuilder private func standardSections(_ e: EntityModel) -> some View {
        if e.domain == "climate" || e.domain == "water_heater" || e.domain == "humidifier" {
            Section("History (24 hours)") {
                ClimateHistoryChart(entityID: e.id, hours: 24, humidity: e.domain == "humidifier")
                    .padding(.vertical, 4)
                statisticsLink(e)
            }
        } else if Self.historyDomains.contains(e.domain) {
            Section("History (24 hours)") {
                HistoryChart(entities: [(e.id, nil)], hours: 24)
                    .padding(.vertical, 4)
                statisticsLink(e)
            }
        } else if !Self.noStatistics.contains(e.domain) {
            Section { statisticsLink(e) }
        }
        if showsLogbook(e) {
            EntityLogbookSections(entity: e, model: logbook)
        }
        liveActivity(e)
        Section("Attributes") {
            ForEach(e.attributes.keys.sorted().filter { !hidden.contains($0) }, id: \.self) { k in
                LabeledContent(Format.humanize(k), value: Format.attributeText(e, k) ?? e.attributes[k]?.displayString ?? "")
            }
            LabeledContent("Entity", value: e.id)
        }
    }

    /// Stateless / momentary entities: nothing to chart.
    private static let noStatistics: Set<String> = ["button", "input_button", "scene", "script", "event", "image", "camera",
                                                    "notify", "tts", "stt", "conversation"]

    /// Lock screen / Dynamic Island, updated while the app runs.
    @ViewBuilder private func liveActivity(_ e: EntityModel) -> some View {
        if activities.enabled, e.exists {
            Section {
                if activities.following.contains(e.id) {
                    Button("Stop Live Activity", systemImage: "pin.slash") { activities.stop(e.id) }
                } else {
                    Button("Follow in Live Activity", systemImage: "pin") { activities.start(e) }
                }
            } footer: {
                Text("Shows the state on the lock screen. Updates while Homatic is open.")
            }
        }
    }

    private func statisticsLink(_ e: EntityModel) -> some View {
        NavigationLink {
            StatisticsScreen(title: nil, entities: [(e.id, nil)])
        } label: {
            Label("Statistics", systemImage: "chart.xyaxis.line")
        }
    }

    private static let historyDomains: Set<String> = ["sensor", "binary_sensor", "input_number", "number"]

    /// Everything but numeric sensors: those have the chart, and HA's logbook skips continuous sensors anyway.
    private func showsLogbook(_ e: EntityModel) -> Bool {
        !(e.domain == "sensor" && (e.numericState != nil || e.unit != nil))
    }

    private let hidden: Set<String> = ["friendly_name", "icon", "entity_picture", "supported_features", "access_token",
                                       "hvac_modes", "options", "editable", "id", "min", "max", "step", "mode"]

    @ViewBuilder private func controls(_ e: EntityModel) -> some View {
        switch e.domain {
        case "light":
            Section {
                Toggle("On", isOn: Binding(get: { e.state == "on" }, set: { _ in store.toggle(e) }))
                if e.state == "on" {
                    BrightnessSlider(entity: e)
                    LightColorControls(entity: e)
                }
            }
        case "switch", "input_boolean", "automation", "siren", "remote":
            Section { Toggle("On", isOn: Binding(get: { e.state == "on" }, set: { _ in store.toggle(e) })) }
        case "fan":
            Section {
                Toggle("On", isOn: Binding(get: { e.state == "on" }, set: { _ in store.toggle(e) }))
                if e.attributes["percentage"] != nil {
                    PercentSlider(value: e.attributes["percentage"]?.double, step: e.attributes["percentage_step"]?.double ?? 1) { v in
                        store.perform("fan", "set_percentage", entityID: e.id, data: ["percentage": .number(v)])
                    }
                }
                if let osc = e.attributes["oscillating"]?.bool {
                    Toggle("Oscillate", isOn: Binding(get: { osc }, set: { v in
                        store.perform("fan", "oscillate", entityID: e.id, data: ["oscillating": .bool(v)])
                    }))
                }
                AttributePicker(title: "Preset", entity: e, options: "preset_modes", current: "preset_mode", service: "set_preset_mode")
            }
        case "humidifier":
            Section {
                Toggle("On", isOn: Binding(get: { e.state == "on" }, set: { _ in store.toggle(e) }))
                AttributePicker(title: "Mode", entity: e, options: "available_modes", current: "mode", service: "set_mode")
            }
            TargetStepper(entity: e, domain: "humidifier", service: "set_humidity", field: "humidity")
        case "climate":
            ClimateControls(entity: e)
        case "water_heater":
            TargetStepper(entity: e, domain: "water_heater", service: "set_temperature")
            Section {
                AttributePicker(title: "Mode", entity: e, options: "operation_list", current: "operation_mode", service: "set_operation_mode")
            }
        case "input_text", "text":
            TextValueControl(entity: e)
        case "input_datetime", "date", "time", "datetime":
            DateTimeControl(entity: e)
        case "alarm_control_panel":
            AlarmControls(entity: e)
        case "valve":
            Section {
                ServiceButtons(entity: e, items: [(String(localized: "cover.open", defaultValue: "Open"), "chevron.up", "open_valve"),
                                                  (String(localized: "Stop"), "stop.fill", "stop_valve"),
                                                  (String(localized: "Close"), "chevron.down", "close_valve")])
                positionSlider(e, service: "set_valve_position")
            }
        case "vacuum":
            Section { ServiceButtons(entity: e, items: [Self.start("start"), Self.pause, (String(localized: "Dock"), "house.fill", "return_to_base")]) }
        case "lawn_mower":
            Section { ServiceButtons(entity: e, items: [Self.start("start_mowing"), Self.pause, (String(localized: "Dock"), "house.fill", "dock")]) }
        case "timer":
            let cancel = (String(localized: "Cancel"), "xmark", "cancel")
            Section {
                switch e.state {
                case "active": ServiceButtons(entity: e, items: [Self.pause, cancel, (String(localized: "Finish"), "checkmark", "finish")])
                case "paused": ServiceButtons(entity: e, items: [Self.start("start"), cancel])
                default: ServiceButtons(entity: e, items: [Self.start("start")])
                }
            }
        case "counter":
            Section {
                ServiceButtons(entity: e, items: [(String(localized: "Decrease"), "minus", "decrement"),
                                                  (String(localized: "Reset"), "arrow.counterclockwise", "reset"),
                                                  (String(localized: "Increase"), "plus", "increment")])
            }
        case "update":
            // supported_features bit 1: install.
            if e.state == "on", Int(e.attributes["supported_features"]?.double ?? 0) & 1 != 0 {
                Section {
                    if e.attributes["in_progress"]?.bool == true {
                        HStack { Text("Installing…"); Spacer(); ProgressView() }
                    } else {
                        Button { store.perform("update", "install", entityID: e.id) } label: {
                            Text("Install \(e.attributes["latest_version"]?.string ?? "")").pendingIndicator()
                        }
                    }
                }
            }
        case "input_select", "select":
            Section {
                Picker("Option", selection: Binding(get: { e.state }, set: { v in
                    store.callService(e.domain, "select_option", entityID: e.id, data: ["option": .string(v)])
                })) {
                    ForEach((e.attributes["options"]?.array ?? []).compactMap(\.string), id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        case "input_number", "number":
            NumberControl(entity: e)
        case "lock":
            Section {
                Button { store.toggle(e) } label: {
                    Text(e.state == "locked" ? String(localized: "Unlock") : String(localized: "Lock")).pendingIndicator()
                }
            }
        case "cover":
            Section {
                HStack {
                    Button { store.perform("cover", "open_cover", entityID: e.id) } label: { Label(String(localized: "cover.open", defaultValue: "Open"), systemImage: "chevron.up") }
                    Spacer()
                    Button { store.perform("cover", "stop_cover", entityID: e.id) } label: { Label("Stop", systemImage: "stop.fill") }
                    Spacer()
                    Button { store.perform("cover", "close_cover", entityID: e.id) } label: { Label("Close", systemImage: "chevron.down") }
                }
                .buttonStyle(.borderless)
                positionSlider(e, service: "set_cover_position")
            }
        case "button", "input_button", "script", "scene":
            Section { Button { store.toggle(e) } label: { Text("Run").pendingIndicator() } }
        case "media_player":
            Section {
                HStack(spacing: 28) {
                    Button { store.callService("media_player", "media_previous_track", entityID: e.id) } label: { Image(systemName: "backward.fill") }
                    Button { store.callService("media_player", "media_play_pause", entityID: e.id) } label: {
                        Image(systemName: e.state == "playing" ? "pause.fill" : "play.fill") }
                    Button { store.callService("media_player", "media_next_track", entityID: e.id) } label: { Image(systemName: "forward.fill") }
                    Spacer()
                    Button { store.callService("media_player", "toggle", entityID: e.id) } label: { Image(systemName: "power") }
                }
                .buttonStyle(.borderless)
                .font(.title3)
                if let v = e.attributes["volume_level"]?.double {
                    Slider(value: Binding(get: { FeatureSlider.unit(v) }, set: { nv in
                        store.callService("media_player", "volume_set", entityID: e.id, data: ["volume_level": .number(nv)]) }), in: 0...1)
                }
            }
        default:
            EmptyView()
        }
    }

    private static func start(_ service: String) -> ServiceButtons.Item {
        (String(localized: "action.start", defaultValue: "Start"), "play.fill", service)
    }

    private static let pause: ServiceButtons.Item = (String(localized: "Pause"), "pause.fill", "pause")

    /// Cover / valve position, when the entity reports one and can be set (supported_features bit 4).
    @ViewBuilder private func positionSlider(_ e: EntityModel, service: String) -> some View {
        if let pos = e.attributes["current_position"]?.double, Int(e.attributes["supported_features"]?.double ?? 0) & 4 != 0 {
            PercentSlider(value: pos) { v in
                store.perform(e.domain, service, entityID: e.id, data: ["position": .number(v)])
            }
        }
    }
}

/// 0…100 % slider that sends once, on release (fan speed, cover / valve position).
struct PercentSlider: View {
    let value: Double?
    var step: Double = 1
    let commit: (Double) -> Void
    @State private var local: Double = 0
    @State private var editing = false

    var body: some View {
        HStack {
            Slider(value: $local, in: 0...100, step: max(step, 1)) { e in
                editing = e
                if !e { commit(local) }
            }
            Text(verbatim: "\(Int(local)) %").monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
        }
        .onAppear { local = value ?? 0 }
        .onChange(of: value) { _, v in if !editing { local = v ?? 0 } }
    }
}

/// A mode list attribute as a picker (`preset_modes` / `preset_mode` → `set_preset_mode`); nothing when the list is empty.
/// The service field is named like the current-value attribute.
struct AttributePicker: View {
    let title: LocalizedStringKey
    let entity: EntityModel
    let options: String
    let current: String
    let service: String
    @Environment(HAStore.self) private var store

    var body: some View {
        let list = (entity.attributes[options]?.array ?? []).compactMap(\.string)
        if !list.isEmpty {
            Picker(title, selection: Binding(get: { entity.attributes[current]?.string ?? "" }, set: { v in
                store.perform(entity.domain, service, entityID: entity.id, data: [current: .string(v)])
            })) {
                ForEach(list, id: \.self) { Text(Format.stateWord($0)).tag($0) }
            }
        }
    }
}

/// A row of service buttons, evenly spread: (title, SF symbol, service in the entity's domain).
struct ServiceButtons: View {
    let entity: EntityModel
    typealias Item = (title: String, symbol: String, service: String)
    let items: [Item]
    @Environment(HAStore.self) private var store

    var body: some View {
        HStack {
            ForEach(items.indices, id: \.self) { i in
                Button { store.perform(entity.domain, items[i].service, entityID: entity.id) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: items[i].symbol).font(.title3)
                        Text(items[i].title).font(.caption)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .buttonStyle(.borderless)
        .disabled(entity.isUnavailable)
    }
}

/// input_text / text: edit, send on return. Password mode starts empty and never shows the value.
struct TextValueControl: View {
    let entity: EntityModel
    @Environment(HAStore.self) private var store
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let password = entity.attributes["mode"]?.string == "password"
        let maxLength = Int(entity.attributes["max"]?.double ?? 255)
        Section {
            Group {
                if password { SecureField("Value", text: $text) } else { TextField("Value", text: $text) }
            }
            .focused($focused)
            .submitLabel(.done)
            .disabled(entity.isUnavailable)
            .onSubmit {
                guard !(password && text.isEmpty) else { return }
                store.perform(entity.domain, "set_value", entityID: entity.id, data: ["value": .string(text)])
            }
            .onChange(of: text) { _, t in if t.count > maxLength { text = String(t.prefix(maxLength)) } }
        }
        .onAppear { sync(password) }
        .onChange(of: entity.state) { _, _ in if !focused { sync(password) } }
    }

    private func sync(_ password: Bool) {
        text = password || entity.isUnavailable || entity.state == "unknown" ? "" : entity.state
    }
}

/// input_datetime / date / time / datetime: a date and/or time picker, debounced like `TargetStepper`.
struct DateTimeControl: View {
    let entity: EntityModel
    @Environment(HAStore.self) private var store
    @State private var picked: Date?
    @State private var sendTask: Task<Void, Never>?

    var body: some View {
        let (hasDate, hasTime) = parts
        var components: DatePickerComponents = []
        if hasDate { components.insert(.date) }
        if hasTime { components.insert(.hourAndMinute) }
        return Section {
            DatePicker("Value", selection: Binding(get: { picked ?? parsed ?? Date.current }, set: change),
                       displayedComponents: components)
                .disabled(entity.isUnavailable)
        }
    }

    private var parts: (date: Bool, time: Bool) {
        switch entity.domain {
        case "date": return (true, false)
        case "time": return (false, true)
        case "datetime": return (true, true)
        default: return (entity.attributes["has_date"]?.bool ?? true, entity.attributes["has_time"]?.bool ?? false)
        }
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    private static let dateF = formatter("yyyy-MM-dd")
    private static let timeF = formatter("HH:mm:ss")
    private static let bothF = formatter("yyyy-MM-dd HH:mm:ss")

    /// The state as a date: HA sends local wall time, except `datetime` (ISO, with offset).
    private var parsed: Date? {
        let s = entity.state
        if entity.domain == "datetime" { return ISO8601DateFormatter().date(from: s) }
        let (hasDate, hasTime) = parts
        if hasDate && hasTime { return Self.bothF.date(from: s) }
        if hasDate { return Self.dateF.date(from: s) }
        // Time only: today at that time, so the picker shows it.
        guard let t = Self.timeF.date(from: s) else { return nil }
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: t)
        return Calendar.current.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: c.second ?? 0, of: Date.current)
    }

    private func change(_ d: Date) {
        picked = d
        sendTask?.cancel()
        sendTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            let (hasDate, hasTime) = parts
            switch entity.domain {
            case "date": store.perform("date", "set_value", entityID: entity.id, data: ["date": .string(Self.dateF.string(from: d))])
            case "time": store.perform("time", "set_value", entityID: entity.id, data: ["time": .string(Self.timeF.string(from: d))])
            case "datetime":
                store.perform("datetime", "set_value", entityID: entity.id, data: ["datetime": .string(ISO8601DateFormatter().string(from: d))])
            default:
                let data: [String: JSON] = hasDate && hasTime ? ["datetime": .string(Self.bothF.string(from: d))]
                    : hasDate ? ["date": .string(Self.dateF.string(from: d))] : ["time": .string(Self.timeF.string(from: d))]
                store.perform("input_datetime", "set_datetime", entityID: entity.id, data: data)
            }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            picked = nil
        }
    }
}

/// alarm_control_panel: the modes it supports (supported_features), disarm when armed; a code field if it wants one.
struct AlarmControls: View {
    let entity: EntityModel
    @Environment(HAStore.self) private var store
    @State private var code = ""

    private static let modes: [(mode: String, feature: Int)] = [("arm_home", 1), ("arm_away", 2), ("arm_night", 4),
                                                                ("arm_vacation", 32), ("arm_custom_bypass", 16)]

    var body: some View {
        let e = entity
        let features = Int(e.attributes["supported_features"]?.double ?? 3)
        let armed = e.state.hasPrefix("armed") || ["triggered", "arming", "pending"].contains(e.state)
        let format = e.attributes["code_format"]?.string
        Section {
            if let format {
                SecureField("Code", text: $code).keyboardType(format == "number" ? .numberPad : .default)
            }
            if armed {
                button(String(localized: "Disarm"), service: "alarm_disarm")
            } else {
                ForEach(Self.modes.filter { features & $0.feature != 0 }, id: \.mode) { m in
                    button(AlarmPanelCard.label(m.mode), service: "alarm_\(m.mode)")
                }
            }
        }
        .disabled(e.isUnavailable)
    }

    private func button(_ title: String, service: String) -> some View {
        Button {
            store.perform("alarm_control_panel", service, entityID: entity.id, data: code.isEmpty ? [:] : ["code": .string(code)])
            code = ""
            Actions.haptic()
        } label: { Text(title).pendingIndicator() }
    }
}

struct BrightnessSlider: View {
    let entity: EntityModel
    @Environment(HAStore.self) private var store
    @State private var value: Double = 0
    @State private var editing = false

    var body: some View {
        HStack {
            Image(systemName: "sun.min")
            Slider(value: $value, in: 1...100, step: 1) { editing = $0 }
            Image(systemName: "sun.max")
        }
        .onAppear { sync() }
        .onChange(of: entity.attributes["brightness"]) { _, _ in if !editing { sync() } }
        .onChange(of: value) { _, v in
            guard editing else { return }
            store.callService("light", "turn_on", entityID: entity.id, data: ["brightness_pct": .number(v)])
        }
    }

    private func sync() { value = ((entity.attributes["brightness"]?.double ?? 0) / 255 * 100).rounded() }
}

struct ClimateControls: View {
    let entity: EntityModel
    @Environment(HAStore.self) private var store

    var body: some View {
        TargetStepper(entity: entity, domain: "climate", service: "set_temperature")
        Section {
            let modes = (entity.attributes["hvac_modes"]?.array ?? []).compactMap(\.string)
            if !modes.isEmpty {
                Picker("Mode", selection: Binding(get: { entity.state }, set: { m in
                    store.callService("climate", "set_hvac_mode", entityID: entity.id, data: ["hvac_mode": .string(m)])
                })) {
                    ForEach(modes, id: \.self) { Text(Format.stateWord($0)).tag($0) }
                }
            }
            AttributePicker(title: "Preset", entity: entity, options: "preset_modes", current: "preset_mode", service: "set_preset_mode")
            AttributePicker(title: "Fan", entity: entity, options: "fan_modes", current: "fan_mode", service: "set_fan_mode")
        }
    }
}

/// Target temperature (or a humidifier's humidity) with debounce, so taps feel instant and the server gets one call.
struct TargetStepper: View {
    let entity: EntityModel
    let domain: String
    let service: String
    /// The target attribute, also the service field: "temperature" or "humidity".
    var field = "temperature"
    @Environment(HAStore.self) private var store
    @State private var target: Double?
    @State private var sendTask: Task<Void, Never>?

    var body: some View {
        let humidity = field == "humidity"
        let step = humidity ? 1 : entity.attributes["target_temp_step"]?.double ?? 0.5
        let minT = entity.attributes[humidity ? "min_humidity" : "min_temp"]?.double ?? (humidity ? 0 : 5)
        let maxT = entity.attributes[humidity ? "max_humidity" : "max_temp"]?.double ?? (humidity ? 100 : 35)
        let current = target ?? entity.attributes[field]?.double
        if let current {
            Section("Target") {
                HStack {
                    Button { change(max(minT, current - step)) } label: { Image(systemName: "minus.circle.fill").font(.largeTitle) }
                    Spacer()
                    Text(verbatim: "\(current.formatted(.number.precision(.fractionLength(step < 1 ? 1 : 0)))) \(humidity ? "%" : "°C")")
                        .font(.system(size: 40, weight: .semibold, design: .rounded))
                        .contentTransition(.numericText())
                    Spacer()
                    Button { change(min(maxT, current + step)) } label: { Image(systemName: "plus.circle.fill").font(.largeTitle) }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(humidity ? HAColor.lightBlue : .orange)
                .disabled(entity.isUnavailable)
            }
        }
    }

    private func change(_ v: Double) {
        withAnimation { target = v }
        Actions.haptic()
        sendTask?.cancel()
        sendTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            store.callService(domain, service, entityID: entity.id, data: [field: .number(v)])
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            target = nil
        }
    }
}

struct NumberControl: View {
    let entity: EntityModel
    @Environment(HAStore.self) private var store

    var body: some View {
        let step = entity.attributes["step"]?.double ?? 1
        let minV = entity.attributes["min"]?.double ?? 0
        let maxV = entity.attributes["max"]?.double ?? 100
        let v = entity.numericState ?? minV
        Section {
            Stepper(value: Binding(get: { v }, set: { nv in
                store.callService(entity.domain, "set_value", entityID: entity.id, data: ["value": .number(nv)])
            }), in: minV...maxV, step: step) {
                Text(Format.stateText(entity)).font(.title3.weight(.semibold))
            }
        }
    }
}
