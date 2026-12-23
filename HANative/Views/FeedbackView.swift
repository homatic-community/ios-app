import SwiftUI

/// The short in-app survey (Profil → Visszajelzés, or the feedback banner). Sent anonymously to auth.homatic.app/feedback.
struct FeedbackView: View {
    enum Phase: Equatable { case editing, sending, sent, failed(String) }

    /// Fixed answers and state instead of an empty form (catalog).
    struct Preset {
        var rating = 0
        var liked = ""
        var disliked = ""
        var nps: Int?
        var email = ""
        var attachLog = false
        var phase = Phase.editing
    }

    let trigger: FeedbackSchedule.Trigger
    var preset: Preset?
    @Environment(HAStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var rating = 0
    @State private var liked = ""
    @State private var disliked = ""
    @State private var nps: Int?
    @State private var email = ""
    @State private var attachLog = false
    @State private var phase = Phase.editing

    init(trigger: FeedbackSchedule.Trigger, preset: Preset? = nil) {
        self.trigger = trigger
        self.preset = preset
        let p = preset ?? Preset()
        _rating = State(initialValue: p.rating)
        _liked = State(initialValue: p.liked)
        _disliked = State(initialValue: p.disliked)
        _nps = State(initialValue: p.nps)
        _email = State(initialValue: p.email)
        _attachLog = State(initialValue: p.attachLog)
        _phase = State(initialValue: p.phase)
    }

    var body: some View {
        Form {
            if phase == .sent {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
                        Text("Thanks for the feedback!").font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            } else {
                form
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Feedback")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(phase == .sending)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if phase == .sending {
                    ProgressView()
                } else if phase != .sent {
                    Button("Send", action: send).disabled(rating == 0)
                }
            }
        }
        .onAppear { if preset == nil { Telemetry.signal("Feedback.opened", ["trigger": trigger.rawValue]) } }
    }

    @ViewBuilder private var form: some View {
        Section("How happy are you with Homatic?") {
            HStack(spacing: 14) {
                ForEach(1...5, id: \.self) { i in
                    Button { rating = i } label: {
                        Image(systemName: i <= rating ? "star.fill" : "star")
                            .font(.title2)
                            .foregroundStyle(i <= rating ? .yellow : .secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("\(i) stars"))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        Section("What do you like?") {
            TextField("Optional", text: $liked, axis: .vertical).lineLimit(2...6)
        }
        Section("What bothers you, what's missing?") {
            TextField("Optional", text: $disliked, axis: .vertical).lineLimit(2...6)
        }
        Section {
            HStack(spacing: 3) {
                ForEach(0...10, id: \.self) { i in
                    Button { nps = nps == i ? nil : i } label: {
                        Text("\(i)")
                            .font(.footnote.monospacedDigit().weight(nps == i ? .bold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(Circle().fill(nps == i ? Color.accentColor : Color.secondary.opacity(0.15)))
                            .foregroundStyle(nps == i ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text("How likely are you to recommend it to a friend?")
        } footer: {
            HStack {
                Text("Not at all")
                Spacer()
                Text("Very likely")
            }
        }
        Section {
            TextField("Email", text: $email)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Toggle("Attach diagnostic log", isOn: $attachLog)
        } footer: {
            Text("Email only if we may write back. Sent along: app and iOS version, device model, language, Home Assistant version – nothing that names your home.")
        }
        if case .failed(let m) = phase {
            Section { Text("Couldn't send: \(m)").foregroundStyle(.red) }
        }
    }

    private func send() {
        guard preset == nil else { return }
        phase = .sending
        let info = Bundle.main.infoDictionary
        var payload = FeedbackClient.Payload(
            trigger: trigger.rawValue, rating: rating, nps: nps,
            liked: liked, disliked: disliked, email: email,
            app_version: info?["CFBundleShortVersionString"] as? String ?? "?",
            build: info?["CFBundleVersion"] as? String ?? "?",
            ios: UIDevice.current.systemVersion, device: FeedbackClient.deviceModel,
            lang: Locale.preferredLanguages.first ?? "?", ha_version: store.connection.haVersion, log: nil)
        let withLog = attachLog
        Task {
            do {
                if withLog {
                    let lines = try? await Task.detached(priority: .userInitiated) { try AppLog.recent() }.value
                    payload.log = lines.map { String(AppLog.export($0).suffix(50_000)) }
                }
                try await FeedbackClient.send(payload)
                Telemetry.signal("Feedback.submitted", ["trigger": trigger.rawValue, "rating": String(rating),
                                                        "nps": nps.map(String.init) ?? "-", "log": String(withLog)])
                FeedbackSchedule.answered()
                phase = .sent
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                dismiss()
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }
}

enum FeedbackClient {
    static let url = URL(string: "https://auth.homatic.app/feedback")!

    struct Payload: Encodable {
        var trigger: String
        var rating: Int
        var nps: Int?
        var liked, disliked, email: String
        var app_version, build, ios, device, lang: String
        var ha_version: String?
        var log: String?
    }

    struct Failed: LocalizedError {
        let status: Int
        var errorDescription: String? { String(localized: "server error (\(status))") }
    }

    static func send(_ payload: Payload) async throws {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONEncoder().encode(payload)
        let (_, res) = try await URLSession.shared.data(for: req)
        let status = (res as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failed(status: status) }
    }

    /// "iPhone16,2" – UIDevice.model is only "iPhone".
    static var deviceModel: String {
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
