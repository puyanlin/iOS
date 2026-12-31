import Shared
import SwiftUI

/// A camera's MJPEG stream on the watch, drawn over the picture of the camera's screen.
struct WatchCameraMJPEGPlayerView: View {
    @StateObject private var model: WatchCameraMJPEGPlayerModel
    private let fills: Bool
    private let earlierFailures: [Error]
    private let onRetry: () -> Void

    /// - Parameters:
    ///   - fills: whether the picture covers the screen, as the one under it does, or shows whole.
    ///   - earlierFailures: what went wrong with the methods tried before this one, for the error
    ///     screen to list when this last one fails too.
    ///   - onRetry: starts the camera over from its most preferred method.
    init(
        server: Server,
        cameraEntityId: String,
        fills: Bool,
        earlierFailures: [Error] = [],
        onRetry: @escaping () -> Void
    ) {
        self._model = .init(wrappedValue: WatchCameraMJPEGPlayerModel(
            server: server,
            cameraEntityId: cameraEntityId
        ))
        self.fills = fills
        self.earlierFailures = earlierFailures
        self.onRetry = onRetry
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let image = model.image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: fills ? .fill : .fit)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .background(.black)
                        .clipped()
                        .accessibilityHidden(true)
                }
                if model.isLoading {
                    WatchCameraLoadingView()
                }
                if let error = model.error {
                    WatchCameraStreamErrorView(
                        details: WatchCameraStream.failureDetails(earlierFailures + [error]),
                        onRetry: onRetry
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }
}

#Preview {
    WatchCameraMJPEGPlayerView(
        server: ServerFixture.standard,
        cameraEntityId: "camera.front_door",
        fills: true,
        onRetry: {}
    )
}
