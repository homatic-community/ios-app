import SwiftUI

/// Profile → Siri, Widgets & Shortcuts: what Siri and the widgets may use, per category (sub-page) and per entity.
struct SiriSettingsView: View {
    /// The catalog `HAStore` saves on connect; the gallery passes its own.
    var items: [EntityCatalog.Item] = EntityCatalog.load()
    @Binding var exposure: SiriExposure
    @State private var query = ""

    private var categories: [(SiriCategory, [EntityCatalog.Item])] {
        SiriCategory.all.compactMap { c in
            let list = items.filter { c.domains.contains($0.domain) }
            return list.isEmpty ? nil : (c, list)
        }
    }

    var body: some View {
        List {
            if query.isEmpty {
                Section {
                    ForEach(categories, id: \.0) { c, list in
                        NavigationLink {
                            SiriCategoryView(category: c, items: list, exposure: $exposure)
                        } label: {
                            HStack {
                                Label(c.title, systemImage: c.symbol)
                                Spacer()
                                Text(summary(c, list)).font(Typo.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("Only what is turned on here can be used with Siri, Shortcuts, widgets and Control Center, e.g. “Turn on Living room light in Homatic”. Stored only on this device; nothing changes in HA.")
                }
            } else {
                Section {
                    ForEach(EntityCatalog.search(query, in: items), id: \.id) { SiriEntityRow(item: $0, exposure: $exposure) }
                }
            }
            if items.isEmpty {
                Text("The list fills in once the app has connected to Home Assistant.").foregroundStyle(.secondary)
            }
        }
        .searchable(text: $query)
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Siri, Widgets & Shortcuts")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func summary(_ c: SiriCategory, _ list: [EntityCatalog.Item]) -> String {
        let on = list.filter { exposure.isExposed($0.id) }.count
        if exposure.allCategories.contains(c.id), on == list.count { return String(localized: "All") }
        if on == 0 { return String(localized: "None") }
        return "\(on) / \(list.count)"
    }
}

/// One category: "all" (new entities included), then each entity.
struct SiriCategoryView: View {
    let category: SiriCategory
    let items: [EntityCatalog.Item]
    @Binding var exposure: SiriExposure
    @State private var query = ""

    var body: some View {
        List {
            if query.isEmpty {
                Section {
                    Toggle(isOn: Binding(get: { exposure.allCategories.contains(category.id) },
                                         set: { exposure.setAll($0, category) })) {
                        Label("All", systemImage: category.symbol)
                    }
                } footer: {
                    Text("With All on, entities added to Home Assistant later are included too; you can still turn single ones off below.")
                }
            }
            Section {
                ForEach(query.isEmpty ? items : EntityCatalog.search(query, in: items), id: \.id) {
                    SiriEntityRow(item: $0, exposure: $exposure)
                }
            }
        }
        .searchable(text: $query)
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle(category.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SiriEntityRow: View {
    let item: EntityCatalog.Item
    @Binding var exposure: SiriExposure

    var body: some View {
        Toggle(isOn: Binding(get: { exposure.isExposed(item.id) }, set: { exposure.set($0, item.id) })) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                    Text(item.id).font(Typo.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: item.symbol)
            }
        }
    }
}

/// The Profile entry: owns the saved choice and tells Siri and the widgets when it changes.
struct SiriSettingsScreen: View {
    @State private var exposure = SiriExposure.load()

    var body: some View {
        SiriSettingsView(exposure: $exposure)
            .onAppear { Telemetry.signal("Feature.siriSettings") }
            .onChange(of: exposure) { _, e in
                Telemetry.signal("Settings.siriExposure", ["allCategories": Telemetry.bucket(e.allCategories.count),
                                                           "included": Telemetry.bucket(e.included.count)])
                e.save()
                HomaticShortcuts.updateAppShortcutParameters()
                WidgetSync.reloadAll()
            }
    }
}
