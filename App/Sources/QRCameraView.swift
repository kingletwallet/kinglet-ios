import AVFoundation
import SwiftUI

/// Live camera preview that reports each QR code string it reads. The strings are hostile
/// input: they go to a decoder that checks everything (`WalletQRScanner`, `QRTransport`).
struct QRCameraView: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> QRCameraController {
        let controller = QRCameraController()
        controller.onCode = onCode
        return controller
    }

    func updateUIViewController(_ controller: QRCameraController, context: Context) {
        controller.onCode = onCode
    }
}

final class QRCameraController: UIViewController, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let capture = CaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var lastCode: String?

    /// AVCaptureSession is thread safe for start and stop, which Apple says to call off the
    /// main thread; it is not marked Sendable, hence the box.
    private nonisolated final class CaptureSession: @unchecked Sendable {
        let session = AVCaptureSession()
        func start() { session.startRunning() }
        func stop() { session.stopRunning() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let session = capture.session
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input)
        else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        preview = layer
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let capture = capture
        Task.detached { capture.start() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let capture = capture
        Task.detached { capture.stop() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        for case let code as AVMetadataMachineReadableCodeObject in objects {
            // The same frame is reported many times a second; pass on each change only.
            guard let text = code.stringValue, text != lastCode else { continue }
            lastCode = text
            onCode?(text)
        }
    }
}

/// Asks for camera access when needed and says what to do when it is refused.
struct CameraAccess {
    enum Status { case allowed, denied, unavailable }

    static func request() async -> Status {
        guard AVCaptureDevice.default(for: .video) != nil else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .allowed
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video) ? .allowed : .denied
        default: return .denied
        }
    }
}

/// A sheet that reads one QR code. `read` returns true when the code was what this sheet is
/// for, which closes it; anything else shows `refusal` and scanning goes on.
struct SingleCodeScanView: View {
    let title: LocalizedStringResource
    let refusal: LocalizedStringResource
    let noCamera: LocalizedStringResource
    let read: (String) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var camera: CameraAccess.Status?
    @State private var rejected = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                switch camera {
                case .allowed?:
                    QRCameraView { code in
                        if read(code) {
                            dismiss()
                        } else {
                            rejected = true
                        }
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 12))
                    .accessibilityLabel("Camera viewfinder")
                case .denied?:
                    Label("Kinglet may not use the camera. Allow it in Settings → Privacy & Security → Camera.",
                          systemImage: "camera.badge.ellipsis")
                case .unavailable?:
                    Label { Text(noCamera) } icon: { Image(systemName: "camera") }
                case nil:
                    ProgressView()
                }
                if rejected {
                    Label { Text(refusal) } icon: { Image(systemName: "exclamationmark.triangle") }
                        .foregroundStyle(.warning)
                }
                Spacer()
            }
            .padding()
            .navigationTitle(Text(title))
            .gradientTitle()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task { camera = await CameraAccess.request() }
        }
    }
}
