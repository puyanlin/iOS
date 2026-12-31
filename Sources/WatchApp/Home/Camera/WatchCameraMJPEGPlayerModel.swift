import Foundation
import Shared
import UIKit

/// Streams a camera's MJPEG proxy on the watch, the last method that can still show a picture.
///
/// The same `MJPEGStreamer` the long look of a camera notification has always used, so a server
/// behind a client certificate or a security exception is reached like any other.
@MainActor
final class WatchCameraMJPEGPlayerModel: ObservableObject {
    @Published private(set) var image: UIImage?
    /// Set when the stream could not start, or ended. There is no method left to fall back to, so
    /// this one is shown.
    @Published private(set) var error: Error?

    var isLoading: Bool {
        image == nil && error == nil
    }

    private let server: Server
    private let cameraEntityId: String
    private var streamer: MJPEGStreamer?

    init(server: Server, cameraEntityId: String) {
        self.server = server
        self.cameraEntityId = cameraEntityId
    }

    func start() {
        guard streamer == nil else { return }
        error = nil

        guard let api = Current.api(for: server) else {
            error = HomeAssistantAPI.APIError.notConfigured
            return
        }
        // Synchronous URL evaluation, as everywhere else on the watch; see `MagicItem.executeViaREST`.
        guard let baseURL = server.activeURLUsingLastKnownNetworkState() else {
            error = ServerConnectionError.noActiveURL(server.info.name)
            return
        }

        let streamer = api.VideoStreamer()
        self.streamer = streamer
        let url = WatchCameraStream.mjpegURL(baseURL: baseURL, cameraEntityId: cameraEntityId)
        // The streamer keeps this callback, so holding the streamer in it would keep both alive
        // after the model has let go of them.
        streamer.streamImages(fromURL: url) { [weak self, weak streamer] image, error in
            Task { @MainActor [weak self, weak streamer] in
                guard let streamer else { return }
                self?.received(image: image, error: error, from: streamer)
            }
        }
    }

    func stop() {
        streamer?.cancel()
        streamer = nil
    }

    private func received(image: UIImage?, error: Error?, from source: MJPEGStreamer) {
        // A frame or an error that was already on its way when the stream was stopped.
        guard source === streamer else { return }
        if let image {
            self.image = image
        } else if let error {
            Current.Log.error("Watch MJPEG stream for \(cameraEntityId) ended: \(error.localizedDescription)")
            stop()
            self.error = error
        }
    }
}
