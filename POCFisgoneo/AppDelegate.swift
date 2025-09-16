import SwiftUI
import AVFoundation
import Vision

@main
struct FaceBlurTextApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @StateObject private var detector = CameraFaceDetector()
    @State private var isAuthorized = false
    @State private var showPermissionAlert = false

    var body: some View {
        ZStack {
            if isAuthorized {
                CameraPreview(session: detector.session)
                    .ignoresSafeArea()

                VStack {
                    Spacer()
                    // 👇 Burbuja que se desenfoca solo en su propio bounds
                    SecretBubble(shouldBlur: detector.faceCount != 1,
                                 text: "Texto confidencial")
                    .padding(.bottom, 40)
                    .animation(.easeInOut(duration: 0.2), value: detector.faceCount)
                }
            } else {
                VStack(spacing: 16) {
                    Text("Se requiere acceso a la cámara")
                        .font(.title2).bold()
                    Button("Solicitar permiso") {
                        requestCameraPermission()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            }
        }
        .onAppear {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                isAuthorized = true
                detector.start()
            case .notDetermined:
                requestCameraPermission()
            default:
                isAuthorized = false
                showPermissionAlert = true
            }
        }
        .alert("Permiso de cámara denegado",
               isPresented: $showPermissionAlert,
               actions: {
                   Button("OK", role: .cancel) {}
               },
               message: {
                   Text("Ve a Ajustes > Privacidad > Cámara para habilitarlo.")
               })
    }

    private func requestCameraPermission() {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async {
                self.isAuthorized = granted
                if granted {
                    detector.start()
                } else {
                    self.showPermissionAlert = true
                }
            }
        }
    }
}

// MARK: - Solo-blur en el área del texto
struct SecretBubble: View {
    let shouldBlur: Bool
    let text: String

    var body: some View {
        ZStack {
            // Fondo del “pill”
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)

            // Texto
            Text(text)
                .font(.system(size: 22, weight: .semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)

            // Capa de blur SOLO dentro de la burbuja
            if shouldBlur {
                VisualEffectBlur(effect: UIBlurEffect(style: .systemMaterial))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .allowsHitTesting(false)
            }
        }
        // ¡Esto hace que el ZStack se ajuste al contenido!
        .fixedSize()
        // Sombra opcional para destacar
        .shadow(radius: 6, y: 2)
    }
}

// MARK: - Wrapper Blur para SwiftUI
struct VisualEffectBlur: UIViewRepresentable {
    var effect: UIVisualEffect?
    func makeUIView(context: Context) -> UIVisualEffectView { UIVisualEffectView(effect: effect) }
    func updateUIView(_ uiView: UIVisualEffectView, context: Context) { uiView.effect = effect }
}

// MARK: - Camera Preview
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.videoPreviewLayer.session = session
        v.videoPreviewLayer.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}

final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var videoPreviewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

// MARK: - Detector con AVFoundation + Vision
final class CameraFaceDetector: NSObject, ObservableObject {
    let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "vision.camera.queue")

    @Published var faceCount: Int = 0

    private var lastCheck = Date(timeIntervalSince1970: 0)
    private let throttle: TimeInterval = 0.2 // ~5 fps

    func start() {
        configureSessionIfNeeded()
        if !session.isRunning { session.startRunning() }
    }

    func stop() { session.stopRunning() }

    private func configureSessionIfNeeded() {
        guard session.inputs.isEmpty else { return }
        session.beginConfiguration()
        session.sessionPreset = .medium

        let device = AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)

        guard let cam = device,
              let input = try? AVCaptureDeviceInput(device: cam),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)

        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }

        if let conn = videoOutput.connection(with: .video), conn.isVideoOrientationSupported {
            conn.videoOrientation = .portrait
        }
        session.commitConfiguration()
    }
}

extension CameraFaceDetector: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        // Throttle
        let now = Date()
        guard now.timeIntervalSince(lastCheck) >= throttle else { return }
        lastCheck = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // Vision: contar caras
        let request = VNDetectFaceRectanglesRequest { [weak self] req, _ in
            let count = (req.results as? [VNFaceObservation])?.count ?? 0
            DispatchQueue.main.async { self?.faceCount = count }
        }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        try? handler.perform([request])
    }
}
