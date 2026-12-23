import AVKit
import SwiftUI

/// `Image frigateEvent frigateMedia="clip"`: the event's clip through the Frigate integration's notifications proxy (the
/// only one serving a single mp4; it must not be turned off in the integration's options), played with the system
/// controls (muted at first). The URL is signed for 10 minutes (`auth/sign_path`); the token never reaches JS.
struct FrigateClipPlayer: View {
    let instance: String
    let eventID: String
    @Environment(HAStore.self) private var store
    @State private var player: AVPlayer?
    /// With a client certificate: loads the clip for AVPlayer (which doesn't hold on to it).
    @State private var loader: CertificateAssetLoader?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black
            if let player {
                VideoPlayer(player: player)
            } else if failed {
                Image(systemName: "video.slash").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: "\(store.connection.baseURL?.absoluteString ?? "")|\(instance)/\(eventID)") {
            player?.pause()
            player = nil
            failed = false
            let path = "/api/frigate/\(instance)/notifications/\(eventID)/clip.mp4"
            guard let signed = await PluginImage.sign(path, store: store, expires: 600), let url = store.connection.absolute(signed) else {
                failed = true
                return
            }
            let (asset, loader) = CertificateAssetLoader.asset(url)
            self.loader = loader
            let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            p.isMuted = true
            player = p
            p.play()
        }
        .onDisappear { player?.pause() }
    }
}
