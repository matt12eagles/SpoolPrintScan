import AVFoundation
import FilamentCore
import SwiftUI

#if targetEnvironment(simulator)
struct TurnScanView: View {
    var subject = ""
    var finished: (Mesh?) -> Void
    var body: some View { Button("Close") { finished(nil) } }
}
#else
/// The phone stays still while the person turns the object a little for each photo.
struct TurnScanView: View {
    var subject = ""
    var finished: (Mesh?) -> Void
    @State private var scan = TurnScan()
    @Environment(\.openURL) private var openURL

    private var object: String { subject.isEmpty ? "object" : subject.lowercased() }

    var body: some View {
        ZStack {
            if scan.showsCamera { CameraPreview(session: scan.camera.session).ignoresSafeArea() } else { Theme.background.ignoresSafeArea() }
            VStack(spacing: 12) {
                HStack {
                    Button("Cancel") { scan.stop(); finished(nil) }
                        .font(.body.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 44)
                        .background(.regularMaterial, in: Capsule())
                    Spacer()
                }
                Spacer()
                controls
            }
            .padding(20)
        }
        .foregroundStyle(Theme.ink)
        .sensoryFeedback(.impact, trigger: scan.photos) { before, now in now > before }
        .task { await scan.start(subject) }
        .onChange(of: scan.model) { _, model in if let model { finished(model) } }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; scan.stop() }
    }

    @ViewBuilder private var controls: some View {
        switch scan.step {
        case .starting: message("Starting the camera.")
        case .shooting:
            message(scan.photos < TurnScan.level
                ? "Prop the phone up so the \(object) fills most of the screen. After each tap you feel, turn the \(object) about 10 degrees, always the same way."
                : "Now raise the phone so it looks down at the \(object), and turn it all the way around once more.")
            Text(scan.photos < TurnScan.level ? "Photo \(scan.photos) of \(TurnScan.level), level" : "Photo \(scan.photos - TurnScan.level) of \(TurnScan.above), from above").font(.headline)
                .padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: Capsule())
            HStack(spacing: 12) {
                Button(scan.automatic ? "Pause" : "Photo every 3 seconds") { scan.automatic.toggle() }.buttonStyle(WideButton(filled: scan.automatic))
                Button("Take a photo") { scan.takePhoto() }.buttonStyle(WideButton(filled: !scan.automatic)).disabled(scan.automatic)
            }
            if scan.photos >= 20 { Button("Build the model now") { scan.build() }.buttonStyle(WideButton()) }
        case .full:
            message("That’s \(scan.photos) photos, enough for a good model.")
            Button("Build the model") { scan.build() }.buttonStyle(WideButton(filled: true))
        case .building(let progress):
            Panel {
                Text("Building the model").font(.headline)
                ProgressView(value: progress)
                Text("This can take a few minutes. Keep the app open.").note()
            }
        case .needsCamera:
            message("SpoolPrintScan needs the camera to scan.")
            Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(WideButton(filled: true))
        case .failed(let reason):
            message(reason)
            Button("Try again") { Task { await scan.start(subject) } }.buttonStyle(WideButton(filled: true))
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.body.weight(.medium)).multilineTextAlignment(.center).padding(14)
            .frame(maxWidth: .infinity).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

@MainActor @Observable
final class TurnScan {
    enum Step: Equatable { case starting, shooting, full, building(Double), needsCamera, failed(String) }

    /// One turn at 10 degrees a photo, then a quicker one from above.
    static let level = 36, above = 24

    private(set) var step = Step.starting
    private(set) var photos = 0
    private(set) var model: Mesh?
    var automatic = false { didSet { if automatic != oldValue { runTimer() } } }
    let camera = StillCamera()
    var showsCamera: Bool { step == .shooting || step == .full }
    private var folder: URL?
    private var timer: Task<Void, Never>?
    private var builder: Task<Void, Never>?
    private var taking = false

    func start(_ subject: String) async {
        stop()
        step = .starting
        guard await AVCaptureDevice.requestAccess(for: .video) else { step = .needsCamera; return }
        let folder = ScanLibrary.newFolder(for: subject)
        do {
            try FileManager.default.createDirectory(at: folder.appending(path: "Images"), withIntermediateDirectories: true)
            self.folder = folder
            try await camera.start()
            step = .shooting
        } catch { step = .failed("The camera couldn’t start. Close other apps that use it and try again. Details: \(error)") }
    }

    func takePhoto() {
        guard step == .shooting, !taking, let folder else { return }
        taking = true
        Task {
            defer { taking = false }
            do {
                let data = try await camera.photo()
                guard self.folder == folder else { return }
                try data.write(to: folder.appending(path: "Images").appending(path: String(format: "IMG_%04d.HEIC", photos + 1)))
                photos += 1
                // The phone has to be moved now, so automatic photos stop.
                if photos == Self.level { automatic = false }
                if photos == Self.level + Self.above { automatic = false; step = .full }
            } catch {
                automatic = false
                print("Scan: photo failed, \(error)")
                step = .failed("A photo couldn’t be saved. Free up some space and try again. Details: \(error)")
            }
        }
    }

    private func runTimer() {
        timer?.cancel()
        guard automatic else { return }
        timer = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { takePhoto() }
            }
        }
    }

    func build() {
        guard let folder else { return }
        automatic = false
        camera.stop()
        step = .building(0)
        print("Scan: building from \(photos) turned photos")
        builder = Task {
            do { model = try await ModelBuilder.build(folder, turned: true) { self.step = .building($0) } }
            catch is CancellationError {}
            catch { if !Task.isCancelled { step = .failed(ModelBuilder.words(for: error)) } }
        }
    }

    func stop() {
        automatic = false
        builder?.cancel()
        camera.stop()
        if let folder, photos < 10 { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        photos = 0
        ScanLibrary.prune()
    }
}

/// Takes photos with depth from the LiDAR sensor, which gives the model its real size.
final class StillCamera: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    enum Problem: Error { case noCamera, noPhoto }

    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    /// Everything below is only touched on this queue.
    private let queue = DispatchQueue(label: "camera")
    private var ready = false
    private var waiting: CheckedContinuation<Data, Error>?

    func start() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                do { try self.setUp(); self.session.startRunning(); done.resume() } catch { done.resume(throwing: error) }
            }
        }
    }

    private func setUp() throws {
        guard !ready else { return }
        guard let device = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back) ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else { throw Problem.noCamera }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input), session.canAddOutput(output) else { throw Problem.noCamera }
        session.addInput(input)
        session.addOutput(output)
        output.isDepthDataDeliveryEnabled = output.isDepthDataDeliverySupported
        output.maxPhotoQualityPrioritization = .quality
        ready = true
    }

    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    func photo() async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            queue.async {
                guard self.waiting == nil, self.session.isRunning else { done.resume(throwing: Problem.noPhoto); return }
                self.waiting = done
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                settings.isDepthDataDeliveryEnabled = self.output.isDepthDataDeliveryEnabled
                settings.photoQualityPrioritization = .quality
                self.output.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = photo.fileDataRepresentation()
        queue.async {
            if let data { self.waiting?.resume(returning: data) } else { self.waiting?.resume(throwing: error ?? Problem.noPhoto) }
            self.waiting = nil
        }
    }

    /// Runs last, also when no photo came, so nobody is left waiting.
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings, error: Error?) {
        queue.async {
            self.waiting?.resume(throwing: error ?? Problem.noPhoto)
            self.waiting = nil
        }
    }
}

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class Screen: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> Screen {
        let view = Screen()
        view.preview.session = session
        view.preview.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: Screen, context: Context) {}
}
#endif
