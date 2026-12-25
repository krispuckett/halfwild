@preconcurrency import AVFoundation
import SwiftUI

/// The camera in the welcome, looking for the Mac's code. The person has just asked for it, so
/// this is where iOS asks for the camera. With no camera to use it says so, and Paste is still
/// there.
struct PairScanner: View {
    /// A code's text, once each; true when it was the right kind and the camera can stop.
    let found: (String) -> Bool
    @State private var state = Camera.asking
    private enum Camera { case asking, on, denied, none }

    var body: some View {
        ZStack {
            switch state {
            case .asking: Color.clear
            case .on:
                ScannerPreview(found: found, failed: { state = .none })
                    .accessibilityLabel("Camera")
                    .accessibilityHint("Point it at the code on your Mac")
            case .denied: note(CameraAccess.words) { OpenSettingsButton() }
            case .none: note("There's no camera here. Paste the link instead.") { EmptyView() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.paper)
        .clipShape(.rect(cornerRadius: Theme.Radius.panel, style: .continuous))
        .task {
            guard AVCaptureDevice.default(for: .video) != nil else { return state = .none }
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: state = .on
            case .notDetermined: state = await AVCaptureDevice.requestAccess(for: .video) ? .on : .denied
            default: state = .denied
            }
        }
    }

    private func note(_ words: String, @ViewBuilder button: () -> some View) -> some View {
        VStack(spacing: 6) {
            Text(words).font(.body).foregroundStyle(Theme.quiet).multilineTextAlignment(.center)
            button()
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .minimumScaleFactor(0.7)
        .padding(20)
    }
}

/// Whether the person has said no to the camera, and what's said then: here, and in the + menu.
enum CameraAccess {
    static let words = "The camera is off for \(Brand.name)."

    static func isOff(_ status: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)) -> Bool {
        status == .denied || status == .restricted
    }
}

/// This app's own pages in the Settings app. Opened by the system itself: the shell's openURL is for the links
/// in replies and takes only web and thread links (LinkPolicy), so a button that went through it did nothing.
@MainActor
enum SettingsApp {
    /// A test's own.
    static var opens: (URL) -> Void = { UIApplication.shared.open($0) }

    /// Where the camera is turned on.
    static func open() { open(UIApplication.openSettingsURLString) }
    static func openNotifications() { open(UIApplication.openNotificationSettingsURLString) }

    private static func open(_ page: String) {
        if let url = URL(string: page) { opens(url) }
    }
}

/// To this app's own page in Settings, where the camera is turned on.
struct OpenSettingsButton: View {
    var body: some View {
        Button("Open Settings") { SettingsApp.open() }
            .font(.system(.body, weight: .medium))
            .foregroundStyle(Theme.accent)
            .frame(minHeight: 44)
    }
}

private struct ScannerPreview: UIViewRepresentable {
    let found: (String) -> Bool
    let failed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.layer.videoGravity = .resizeAspectFill
        view.layer.session = context.coordinator.session
        if !context.coordinator.start() { Task { @MainActor in failed() } }
        return view
    }

    func updateUIView(_ view: Preview, context: Context) {}

    static func dismantleUIView(_ view: Preview, coordinator: Coordinator) { coordinator.stop() }

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        override var layer: AVCaptureVideoPreviewLayer { super.layer as! AVCaptureVideoPreviewLayer }
    }

    @MainActor
    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        /// Started and stopped off the main thread, as AVFoundation asks; the session takes its
        /// own calls in turn.
        nonisolated(unsafe) let session = AVCaptureSession()
        private let found: (String) -> Bool
        private var last: String?
        private var done = false

        init(found: @escaping (String) -> Bool) { self.found = found }

        func start() -> Bool {
            guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
                  session.canAddInput(input) else { return false }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return false }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            guard output.availableMetadataObjectTypes.contains(.qr) else { return false }
            output.metadataObjectTypes = [.qr]
            let session = session
            DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
            return true
        }

        func stop() {
            let session = session
            DispatchQueue.global(qos: .userInitiated).async { session.stopRunning() }
        }

        nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                                        from connection: AVCaptureConnection) {
            guard let text = objects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
            // The delegate's queue is the main one.
            MainActor.assumeIsolated { read(text) }
        }

        /// Each code is tried once, however many frames it's in.
        private func read(_ text: String) {
            guard !done, text != last else { return }
            last = text
            done = found(text)
        }
    }
}
