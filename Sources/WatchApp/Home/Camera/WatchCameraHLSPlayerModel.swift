import AVFoundation
import Combine
import Foundation
import Shared

/// Plays a camera's HLS stream on the watch, and says so when it can't.
///
/// The same steps as the phone's `CameraStreamHLSView`: `stream_camera` over the webhook starts the
/// stream and names its playlist, an `AVPlayer` plays it, and `CameraHLSPlaybackRecovery` brings it
/// back when the live playlist makes the player pause. What differs is what the watch cannot do. It
/// has no way to fetch a stream on AVFoundation's behalf, so a server that needs one is skipped
/// (`WatchCameraStream.hlsURL`), and a player that never produces a frame, or stops producing them,
/// has to be given up on by the clock, because nothing else will report it: with the camera gone the
/// player waits for the next segment for as long as it is left to.
@MainActor
final class WatchCameraHLSPlayerModel: ObservableObject {
    @Published private(set) var player: AVPlayer?
    /// True until the first frame is on screen, and again whenever the picture stops moving.
    @Published private(set) var isLoading = true
    /// Whether the stream has shown a frame. Until then the picture of the camera's screen is what
    /// there is to look at, so nothing is drawn over it.
    @Published private(set) var hasVideo = false
    /// The size of the video, once the player knows it.
    @Published private(set) var videoSize: CGSize = .zero

    private let server: Server
    private let cameraEntityId: String
    private let startupTimeout: TimeInterval
    private let recovery: CameraHLSPlaybackRecovery
    private let onUnsupported: (Error) -> Void

    private var hasGivenUp = false
    private var startedAt: Date?
    private var loading: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var observations: Set<AnyCancellable> = []

    init(
        server: Server,
        cameraEntityId: String,
        startupTimeout: TimeInterval = WatchCameraStream.hlsStartupTimeout,
        recovery: CameraHLSPlaybackRecovery = CameraHLSPlaybackRecovery(),
        onUnsupported: @escaping (Error) -> Void
    ) {
        self.server = server
        self.cameraEntityId = cameraEntityId
        self.startupTimeout = startupTimeout
        self.recovery = recovery
        self.onUnsupported = onUnsupported
    }

    func start() {
        guard loading == nil, !hasGivenUp else { return }
        isLoading = true
        hasVideo = false
        startedAt = Current.date()
        loading = Task { [weak self] in
            await self?.load()
        }
        giveUp(after: startupTimeout, with: WatchCameraStream.StreamError.hlsNeverStarted)
    }

    func stop() {
        loading?.cancel()
        loading = nil
        watchdog?.cancel()
        watchdog = nil
        observations.removeAll()
        recovery.stop()
        player?.pause()
        player = nil
    }

    private func load() async {
        guard let api = Current.api(for: server) else {
            giveUp(with: HomeAssistantAPI.APIError.notConfigured)
            return
        }
        do {
            let response = try await api.StreamCamera(entityId: cameraEntityId).asyncValue()
            guard !Task.isCancelled else { return }
            // Synchronous URL evaluation, as everywhere else on the watch; see `MagicItem.executeViaREST`.
            guard let baseURL = server.activeURLUsingLastKnownNetworkState() else {
                throw ServerConnectionError.noActiveURL(server.info.name)
            }
            let url = try WatchCameraStream.hlsURL(
                for: response,
                baseURL: baseURL,
                connection: server.info.connection
            )
            play(url)
        } catch {
            guard !Task.isCancelled else { return }
            giveUp(with: error)
        }
    }

    private func play(_ url: URL) {
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        // A camera on the wrist plays silent: without headphones the watch's speaker is the only way
        // out for the sound, and it would play to the whole room.
        player.isMuted = true
        recovery.begin()

        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                guard status == .failed else { return }
                self?.giveUp(with: item?.error ?? WatchCameraStream.StreamError.noHLSAvailable)
            }
            .store(in: &observations)
        item.publisher(for: \.presentationSize)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] size in
                self?.videoSize = size
            }
            .store(in: &observations)
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak player] status in
                guard let self, let player else { return }
                if status == .playing {
                    videoStarted()
                } else if hasVideo {
                    videoStalled()
                }
                recovery.timeControlChanged(to: status, of: player)
            }
            .store(in: &observations)

        self.player = player
        player.play()
    }

    private func videoStarted() {
        watchdog?.cancel()
        watchdog = nil
        isLoading = false
        guard !hasVideo else { return }
        hasVideo = true
        if let startedAt {
            let seconds = String(format: "%.1f", Current.date().timeIntervalSince(startedAt))
            Current.Log.info("Watch HLS stream for \(cameraEntityId) playing after \(seconds)s")
        }
    }

    /// The picture stopped: the player is waiting for more of the stream, or paused by itself. Either
    /// passes within seconds on a camera that is still there.
    private func videoStalled() {
        isLoading = true
        guard watchdog == nil else { return }
        giveUp(after: WatchCameraStream.hlsStallTimeout, with: WatchCameraStream.StreamError.hlsStalled)
    }

    private func giveUp(after timeout: TimeInterval, with error: WatchCameraStream.StreamError) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.giveUp(with: error)
        }
    }

    /// Hands over to the next method, once. A stream that fails after it played is given up on too:
    /// the MJPEG proxy keeps a picture on screen where a dead player would keep its last frame.
    private func giveUp(with error: Error) {
        guard !hasGivenUp else { return }
        hasGivenUp = true
        Current.Log.info("Watch HLS stream for \(cameraEntityId) given up: \(error)")
        stop()
        onUnsupported(error)
    }
}
