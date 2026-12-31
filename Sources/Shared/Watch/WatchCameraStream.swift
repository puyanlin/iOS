import Foundation

/// Where the watch finds a camera's streams.
///
/// The watch plays a camera over the two methods that are plain HTTP, HLS and the MJPEG proxy; see
/// `CameraPlayerType.supportedOnThisPlatform` for why WebRTC is not one of them. Both hang off the
/// URL the watch reaches the server at, and neither can be handed to the paired iPhone the way a
/// single request can: a stream has to arrive on the watch itself.
public enum WatchCameraStream {
    /// How long the HLS player may take to show its first frame before the next method is tried.
    ///
    /// Home Assistant starts the stream worker on the first request and has nothing to serve until
    /// the camera has delivered a few segments, and the player then buffers before it starts: a
    /// stream that was not running took 19 seconds to play against a local test camera, and 9 when
    /// it was. This is well past that, for a player that is not slow but stuck, which unlike a
    /// failed request would otherwise never say so.
    public static let hlsStartupTimeout: TimeInterval = 45

    /// How long a stream that was playing may stand still before the next method is tried.
    ///
    /// When the camera goes away the server stops adding segments, and the player neither fails nor
    /// pauses: it waits, on its last frame, for as long as it is left to. A stream that only fell
    /// behind is back within a few seconds.
    public static let hlsStallTimeout: TimeInterval = 20

    public enum StreamError: LocalizedError, Equatable {
        /// The server has no HLS stream for this camera.
        case noHLSAvailable
        /// The server asks for a client certificate, or is trusted through a security exception.
        /// On the phone the app fetches such a stream for AVFoundation, which watchOS has no way to
        /// do (`AVAssetResourceLoader` does not exist there), so the stream would never load.
        case hlsNeedsAppSession
        /// The HLS player showed nothing within `hlsStartupTimeout`.
        case hlsNeverStarted
        /// The HLS player stood still for `hlsStallTimeout`.
        case hlsStalled
        /// The MJPEG stream ended without saying why.
        case mjpegEnded

        /// What the error screen shows for it under "Show details", in the words the camera
        /// notification on the iPhone uses for the same failures.
        public var errorDescription: String? {
            switch self {
            case .noHLSAvailable, .hlsNeedsAppSession, .hlsNeverStarted, .hlsStalled:
                return L10n.Extensions.NotificationContent.Error.Request.hlsUnavailable
            case .mjpegEnded:
                return L10n.CameraPlayer.Errors.noStreamAvailable
            }
        }
    }

    /// The size a stream of `video` size is drawn at to cover `bounds` (`fills`), as the picture of the
    /// camera's screen does, or to show all of it. A video that has no size yet takes the bounds.
    public static func size(of video: CGSize, in bounds: CGSize, fills: Bool) -> CGSize {
        guard video.width > 0, video.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let scales = [bounds.width / video.width, bounds.height / video.height]
        let scale = (fills ? scales.max() : scales.min()) ?? 1
        return CGSize(width: video.width * scale, height: video.height * scale)
    }

    /// What the error screen puts behind "Show details": what each method that was tried said, in
    /// the order they were tried, as the camera notification on the iPhone lists them.
    ///
    /// A server the watch has no URL for comes with where to fix that, as a home item that cannot
    /// run does. An error that does not explain itself (a type and a number) reads as no stream, and
    /// a reason two methods share is given once.
    public static func failureDetails(_ failures: [Error]) -> String {
        var descriptions: [String] = []
        for failure in failures {
            let description: String
            if failure.isNoActiveURLError {
                description = [failure.localizedDescription, L10n.Watch.Home.Run.Error.noActiveUrlHint]
                    .joined(separator: "\n\n")
            } else if failure is LocalizedError {
                description = failure.localizedDescription
            } else {
                description = L10n.CameraPlayer.Errors.noStreamAvailable
            }
            if !descriptions.contains(description) {
                descriptions.append(description)
            }
        }
        return descriptions.joined(separator: "\n\n")
    }

    /// The MJPEG proxy for a camera, which the server serves for every camera it can take a still
    /// image from.
    public static func mjpegURL(baseURL: URL, cameraEntityId: String) -> URL {
        baseURL.appendingPathComponent("api/camera_proxy_stream/\(cameraEntityId)")
    }

    /// The playlist of the stream the server started for `stream_camera`.
    ///
    /// Throws when the camera has no HLS stream, which is how the server answers for a camera that
    /// only streams over WebRTC or does not stream at all, and when the watch could not load one
    /// from this server. Either way the player moves on to MJPEG.
    public static func hlsURL(
        for response: StreamCameraResponse,
        baseURL: URL,
        connection: ConnectionInfo
    ) throws -> URL {
        guard let hlsPath = response.hlsPath, !hlsPath.isEmpty else {
            throw StreamError.noHLSAvailable
        }
        let url = CameraHLSStream.playlistURL(baseURL: baseURL, hlsPath: hlsPath)
        guard !CameraHLSStream.needsCustomLoading(url: url, connection: connection) else {
            throw StreamError.hlsNeedsAppSession
        }
        return url
    }
}
