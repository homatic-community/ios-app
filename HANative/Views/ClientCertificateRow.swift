import SwiftUI
import UniformTypeIdentifiers

/// mTLS: import (`.p12` / `.pfx` + its password), show and remove the client certificate. Takes effect at once (Keychain);
/// `onChange` reconnects with it. Server settings and the onboarding's server step.
struct ClientCertificateRow: View {
    /// Catalog: shown instead of the Keychain's.
    var preset: ClientCertificate.Info?
    var onChange: () -> Void = {}
    @State private var info: ClientCertificate.Info?
    @State private var importing = false
    /// The picked file, waiting for its password.
    @State private var picked: Data?
    @State private var password = ""
    @State private var error: String?
    @State private var confirmRemove = false

    private static let types: [UTType] = [UTType(filenameExtension: "p12"), UTType(filenameExtension: "pfx")].compactMap { $0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let info {
                HStack(spacing: 12) {
                    if let expires = info.expires, expires < .now {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title3)
                    } else {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).font(.title3)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(info.name)
                        if let expires = info.expires {
                            Text(expires < .now ? "Expired \(expires, format: .dateTime.year().month().day())"
                                                : "Expires \(expires, format: .dateTime.year().month().day())")
                                .font(.caption).foregroundStyle(expires < .now ? .red : .secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Button("Remove", role: .destructive) { confirmRemove = true }
                        .buttonStyle(.borderless)
                }
            } else {
                Button { importing = true } label: { Label("Import certificate…", systemImage: "doc.badge.plus") }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear { info = preset ?? ClientCertificate.info }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.types) { result in
            error = nil
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                picked = try Data(contentsOf: url)
                password = ""
            } catch {
                self.error = error.localizedDescription
            }
        }
        .alert("Certificate password", isPresented: Binding(get: { picked != nil }, set: { if !$0 { picked = nil } })) {
            SecureField("Password", text: $password)
            Button("Import", action: install)
            Button("Cancel", role: .cancel) { picked = nil }
        } message: {
            Text("The password the file was exported with.")
        }
        .confirmationDialog("Remove the client certificate?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                ClientCertificate.remove()
                info = nil
                Telemetry.signal("Settings.clientCertificate", ["action": "removed"])
                onChange()
            }
        } message: {
            Text("A server that asks for it can't be reached without it.")
        }
    }

    private func install() {
        guard let data = picked else { return }
        picked = nil
        do {
            info = try ClientCertificate.install(data, password: password)
            error = nil
            Telemetry.signal("Settings.clientCertificate", ["action": "imported"])
            onChange()
        } catch {
            self.error = error.localizedDescription
            Telemetry.signal("Settings.clientCertificate", ["action": "failed", "kind": Telemetry.kind(error)])
        }
        password = ""
    }
}
