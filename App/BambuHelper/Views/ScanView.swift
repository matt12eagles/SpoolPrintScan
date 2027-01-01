import AVFoundation
import FilamentCore
import RealityKit
import SwiftUI

#if targetEnvironment(simulator)
struct ImproveView: View {
    var scan: ScanLibrary.Scan
    var finished: (Bool) -> Void
    var body: some View { Button("Close") { finished(false) } }
}

/// The simulator has no camera, so there is nothing to scan with.
struct ScanView: View {
    var subject = ""
    var finished: (Mesh?) -> Void
    /// The App Store pictures show the app as it is on an iPhone Pro.
    static let isSupported = ProcessInfo.processInfo.environment["SAMPLE_INVENTORY"] != nil
    var body: some View { Button("Close") { finished(nil) } }
}
#else
/// Walks the person around an object, then builds a model from the photos and LiDAR.
struct ScanView: View {
    /// What the person is scanning, such as "dinosaur".
    var subject = ""
    var finished: (Mesh?) -> Void
    @State private var scan = ObjectScan()
    /// Shows the points found so far instead of the camera.
    @State private var showsCaptured = false
    @State private var turningOver = false
    @Environment(\.openURL) private var openURL

    static var isSupported: Bool { ObjectCaptureSession.isSupported && PhotogrammetrySession.isSupported }

    private var object: String { subject.isEmpty ? "object" : subject.lowercased() }

    var body: some View {
        ZStack {
            if let session = scan.session {
                if showsCaptured, scan.step == .passDone { captured(session).background(Theme.background).ignoresSafeArea() }
                else { ObjectCaptureView(session: session).ignoresSafeArea() }
            }
            else { Theme.background.ignoresSafeArea() }
            VStack(spacing: 12) {
                HStack {
                    Button("Cancel") { scan.stop(); finished(nil) }
                        .font(.body.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 44)
                        .background(.regularMaterial, in: Capsule())
                    Spacer()
                    if scan.step == .capturing || scan.step == .passDone, let views = scan.views { ViewDial(views: views).frame(width: 104, height: 104) }
                }
                Spacer()
                controls
            }
            .padding(20)
        }
        .foregroundStyle(Theme.ink)
        // A tap in the hand for every photo.
        .sensoryFeedback(.impact, trigger: scan.photos) { before, now in now > before }
        .task { await scan.start(subject) }
        .onDisappear { scan.stop() }
        .onChange(of: scan.model) { _, model in if let model { finished(model) } }
        // Keeps the screen on while the model is built.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    @ViewBuilder private var controls: some View {
        switch scan.step {
        case .starting:
            message(scan.isSlow ? "The camera is taking longer than it should. Move the phone around a little, or start it again." : "Starting the camera. Move the phone around slowly.")
            if scan.isSlow { Button("Start it again") { Task { await scan.start(subject) } }.buttonStyle(WideButton(filled: true)) }
        case .aiming:
            message(scan.hint ?? "Point the dot at the middle of the \(object). Leave space around it.")
            Button("Find the \(object)") { scan.detect() }.buttonStyle(WideButton(filled: true))
        case .framing:
            message("Drag the sides of the box so there is some empty space on every side of the \(object). A side that touches the box can come out cut off flat. Keep other things outside.")
            Button("Yes, scan it") { scan.capture() }.buttonStyle(WideButton(filled: true))
            Button("No, pick again") { scan.pickAgain() }.buttonStyle(WideButton())
        case .capturing:
            message(scan.hint.map { scan.isHolding ? "\($0) Photos are on hold until then." : $0 } ?? scan.coaching ?? "Your phone taps for each photo. Leave the \(object) where it is and walk all the way around it, slowly. Ignore the ring if it doesn’t fill up.")
            Text("Lap \(scan.rounds + 1) of 3, \(scan.roundPhotos) photos\(scan.around.map { ", \(Int($0.share * 100))% around" } ?? "")").font(.headline)
                .padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: Capsule())
            HStack(spacing: 12) {
                Button("Take a photo") { scan.takePhoto() }.buttonStyle(WideButton()).disabled(!scan.canTakePhoto)
                Button("End this lap") { scan.endRound() }.buttonStyle(WideButton(filled: scan.lapIsGood)).disabled(scan.roundPhotos < 10)
            }
        case .passDone where turningOver:
            message(scan.cannotFlip ? "The \(object) looks too plain to join its bottom to the rest. A few stickers or strips of tape help, but then all laps have to be done again with them on." : "Lay the \(object) on its side so the bottom shows. Keep the light the same and don’t change its shape. Then box it in again and do one more lap.")
            Button("It’s on its side, scan it") { turningOver = false; showsCaptured = false; scan.nextPass(flipped: true) }.buttonStyle(WideButton(filled: true))
            Button("Back") { turningOver = false }.buttonStyle(WideButton())
        case .passDone:
            message(scan.rounds < 3 ? "Lap \(scan.rounds) of 3 is done, with \(scan.photos) photos. Go around again \(scan.rounds == 1 ? "from lower down" : "from above") for a much better model." : "All 3 laps are done, with \(scan.photos) photos. You can scan the bottom too, or build the model now.")
            Button("Build the model") { scan.finish() }.buttonStyle(WideButton(filled: scan.rounds >= 3))
            Button("Go around again") { showsCaptured = false; scan.nextPass(flipped: false) }.buttonStyle(WideButton(filled: scan.rounds < 3))
            HStack(spacing: 12) {
                Button("Scan the bottom") { turningOver = true }.buttonStyle(WideButton())
                Button(showsCaptured ? "Show camera" : "See what’s missing") { showsCaptured.toggle(); scan.pause(showsCaptured) }.buttonStyle(WideButton())
            }
        case .building(let progress):
            Panel {
                Text("Building the model").font(.headline)
                ProgressView(value: progress)
                Text("This can take a few minutes. Keep the app open.").note()
            }
        case .filling(let progress):
            Panel {
                Text("Trying the skipped photos again").font(.headline)
                ProgressView(value: progress)
                Text("Some photos didn’t line up, so the app builds the model once more to see more of the \(object).").note()
            }
        case .blind(let gap):
            message("The photos that lined up leave out about \(gap >= 150 ? "half" : gap >= 105 ? "a third" : "a quarter") of the way around the \(object), so the app guessed that side. For a better one, scan again in more light, with smaller steps and the whole \(object) in view.")
            Button("Scan again") { Task { await scan.start(subject) } }.buttonStyle(WideButton(filled: true))
            Button("Use it anyway") { scan.useAnyway() }.buttonStyle(WideButton())
        case .mending(let progress):
            Panel {
                Text("Bringing back a side that was cut off").font(.headline)
                ProgressView(value: progress)
                Text("Part of the \(object) reached past the box, so the app builds the model once more without it.").note()
            }
        case .needsCamera:
            message("SpoolPrintScan needs the camera to scan.")
            Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }.buttonStyle(WideButton(filled: true))
        case .failed(let reason):
            message(reason)
            Button("Try again") { Task { await scan.start(subject) } }.buttonStyle(WideButton(filled: true))
        }
    }

    /// The surface found so far, and where each photo was taken.
    @ViewBuilder private func captured(_ session: ObjectCaptureSession) -> some View {
        if #available(iOS 18.0, *) { ObjectCapturePointCloudView(session: session).showShotLocations() } else { ObjectCapturePointCloudView(session: session) }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.body.weight(.medium)).multilineTextAlignment(.center).padding(14)
            .frame(maxWidth: .infinity).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

@MainActor @Observable
final class ObjectScan {
    enum Step: Equatable {
        case starting, aiming, framing, capturing, passDone, building(Double), filling(Double), mending(Double), blind(Int), needsCamera, failed(String)
    }

    private(set) var step = Step.starting
    private(set) var session: ObjectCaptureSession?
    private(set) var hint: String?
    private(set) var model: Mesh?
    /// A model with a side that no photo shows, until the person decides about it.
    private var guessed: Mesh?
    private var folder: URL?
    /// The camera has been starting for longer than it normally takes.
    private(set) var isSlow = false
    private(set) var photos = 0
    private(set) var rounds = 0
    private(set) var canTakePhoto = false
    private var photosBefore = 0
    var roundPhotos: Int { photos - photosBefore }
    /// How far around this lap went. Nil when iOS can't tell, before iOS 18.
    private(set) var around: LapCoverage?
    /// Every side seen in all laps so far. Nil before iOS 18, like `around`.
    private(set) var views: ViewMap?
    /// Automatic photos wait for better light or a steadier hand.
    private(set) var isHolding = false
    /// The bottom can't be joined to the rest, because the object has too little pattern.
    private(set) var cannotFlip = false
    private var looker: Task<Void, Never>?

    /// Where to walk next, once there is enough to tell.
    var coaching: String? {
        guard roundPhotos >= 6, let views else { return nil }
        guard let gap = views.nextGap else { return lapIsGood ? "You’ve been all the way around at this height. End this lap, then change your height." : nil }
        let way = gap > 0 ? "right" : "left"
        return abs(gap) <= 40 ? "Keep going to your \(way), slowly." : "There’s a gap \(abs(gap)) degrees to your \(way)."
    }
    /// Enough photos for neighboring ones to overlap, from every side.
    var lapIsGood: Bool { roundPhotos >= 18 && around?.isAllAround ?? (roundPhotos >= 25) }
    private var watcher: Task<Void, Never>?
    private var builder: Task<Void, Never>?

    func start(_ subject: String) async {
        stop()
        step = .starting
        guard await AVCaptureDevice.requestAccess(for: .video) else { step = .needsCamera; return }
        let folder = ScanLibrary.newFolder(for: subject)
        let images = folder.appending(path: "Images"), checkpoints = folder.appending(path: "Checkpoints")
        do {
            for place in [images, checkpoints] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        } catch { step = .failed("There isn’t enough free space to scan."); return }
        self.folder = folder
        let session = ObjectCaptureSession()
        var settings = ObjectCaptureSession.Configuration()
        settings.checkpointDirectory = checkpoints
        // Extra photos that a Mac can use to rebuild the scan in more detail.
        settings.isOverCaptureEnabled = true
        session.start(imagesDirectory: images, configuration: settings)
        if #available(iOS 18.0, *) { session.shouldPlayHaptics = false }
        self.session = session
        if #available(iOS 18.0, *) { watchAngles(in: images) }
        // The session's update streams skip a change that happens before anyone listens, so this looks at its state directly.
        watcher = Task { [weak self] in
            let began = Date()
            var last = "", passDone = false
            while !Task.isCancelled {
                guard let self, self.session === session else { return }
                let state = session.state, name = "\(state)"
                if name != last {
                    last = name
                    print("Scan: \(name)")
                    self.moved(to: state)
                }
                if session.userCompletedScanPass != passDone {
                    passDone = session.userCompletedScanPass
                    if passDone, self.step == .capturing { self.endRound() }
                }
                // Only real changes are stored, so the camera view isn't redrawn five times a second.
                let slow = self.step == .starting && Date().timeIntervalSince(began) > 10, hint = Self.words(for: session.feedback)
                if self.isSlow != slow { self.isSlow = slow }
                if self.photos != session.numberOfShotsTaken { self.photos = session.numberOfShotsTaken }
                if self.canTakePhoto != session.canRequestImageCapture { self.canTakePhoto = session.canRequestImageCapture }
                self.hold(session)
                let plain = session.feedback.contains(.objectNotFlippable)
                if self.cannotFlip != plain { self.cannotFlip = plain }
                if self.hint != hint {
                    self.hint = hint
                    print("Scan: \(self.photos) photos, \(session.feedback), tracking \(session.cameraTracking)")
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    /// Dark and blurred photos make the model worse, so automatic photos stop until it's better.
    private func hold(_ session: ObjectCaptureSession) {
        guard #available(iOS 18.0, *) else { return }
        let bad = step == .capturing && !session.feedback.isDisjoint(with: [.environmentTooDark, .movingTooFast])
        if session.isAutoCaptureEnabled == bad { session.isAutoCaptureEnabled = !bad }
        if isHolding != bad { isHolding = bad }
    }

    func pause(_ on: Bool) { if on { session?.pause() } else { session?.resume() } }

    func detect() { if session?.startDetecting() == false { print("Scan: no object to detect") } }
    func pickAgain() { _ = session?.resetDetection() }
    func capture() { session?.startCapturing() }
    func finish() { session?.finish() }

    func nextPass(flipped: Bool) {
        if session?.isPaused == true { session?.resume() }
        // Its sides point elsewhere once it lies down.
        if flipped, views != nil { views = ViewMap() }
        if flipped { session?.beginNewScanPassAfterFlip() } else { session?.beginNewScanPass() }
        photosBefore = photos
        if around != nil { around = LapCoverage() }
        step = .capturing
    }

    /// Each saved photo says where the camera was and where the object's box is.
    @available(iOS 18.0, *)
    private func watchAngles(in images: URL) {
        around = LapCoverage()
        views = ViewMap()
        looker = Task { [weak self] in
            var tries: [String: Int] = [:]
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                for file in (try? FileManager.default.contentsOfDirectory(at: images, includingPropertiesForKeys: nil)) ?? [] where tries[file.lastPathComponent, default: 0] < 3 {
                    guard !Task.isCancelled else { return }
                    let offset = await Task.detached(priority: .utility) { () -> SIMD3<Float>? in
                        guard let photo = try? PhotogrammetrySample(contentsOf: file), let camera = photo.camera?.transform.columns.3, let box = photo.boundingBox?.columns.3 else { return nil }
                        return SIMD3(camera.x - box.x, camera.y - box.y, camera.z - box.z)
                    }.value
                    // A photo that is still being written is read again later.
                    tries[file.lastPathComponent] = offset == nil ? tries[file.lastPathComponent, default: 0] + 1 : 3
                    if let offset, self?.step == .capturing {
                        self?.around?.add(angle: Double(atan2(offset.x, offset.z)))
                        self?.views?.add(offset: offset)
                    }
                }
            }
        }
    }

    func takePhoto() { session?.requestImageCapture() }

    func endRound() {
        rounds += 1
        print("Scan: lap \(rounds) ended with \(photos) photos, around: \(around?.share ?? -1), ring full: \(session?.userCompletedScanPass == true)")
        step = .passDone
    }

    /// Ends the scan. The photos of a real attempt are kept for a while, so it can be rebuilt.
    func stop() {
        watcher?.cancel()
        looker?.cancel()
        around = nil
        views = nil
        isHolding = false
        cannotFlip = false
        builder?.cancel()
        session?.cancel()
        session = nil
        hint = nil
        isSlow = false
        if let folder, photos < 10 { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        guessed = nil
        photos = 0
        rounds = 0
        photosBefore = 0
        canTakePhoto = false
        ScanLibrary.prune()
    }

    private func moved(to state: ObjectCaptureSession.CaptureState) {
        switch state {
        case .initializing: step = .starting
        case .ready: step = .aiming
        case .detecting: step = .framing
        case .capturing: step = .capturing
        case .finishing: looker?.cancel(); step = .building(0)
        case .completed: builder = Task { await build() }
        case .failed(let error):
            session = nil
            step = .failed("The scan stopped. Try again in brighter, even light. If it keeps happening, send this to whoever gave you the app: \(error)")
        @unknown default: break
        }
    }

    private func build() async {
        // The camera has to be off before the photos can be processed.
        session = nil
        guard let folder else { return }
        do {
            let scan = ScanLibrary.Scan(folder: folder)
            let first = try await ModelBuilder.build(folder) { [weak self] in self?.step = .building($0) }
            let filled = try await ModelBuilder.mendGap(scan, first) { [weak self] in self?.step = .filling($0) }
            let made = try await ModelBuilder.mendCut(scan, filled ?? first, detailed: filled != nil) { [weak self] in self?.step = .mending($0) } ?? filled ?? first
            if let spot = ModelBuilder.blindSpot(of: scan.firstModel, made, in: folder), spot.isWide {
                guessed = made
                step = .blind(Int(spot.gap))
            } else { model = made }
        } catch is CancellationError {
        } catch { step = .failed(ModelBuilder.words(for: error)) }
    }

    func useAnyway() { model = guessed }

    private static func words(for feedback: Set<ObjectCaptureSession.Feedback>) -> String? {
        if feedback.contains(.objectTooClose) { return "Move back a little." }
        if feedback.contains(.objectTooFar) { return "Move closer." }
        if feedback.contains(.movingTooFast) { return "Move more slowly." }
        if feedback.contains(.environmentTooDark) { return "It’s too dark. Turn on more light." }
        if feedback.contains(.environmentLowLight) { return "More light would help." }
        if feedback.contains(.outOfFieldOfView) { return "Point the camera at the object." }
        if #available(iOS 17.4, *), feedback.contains(.objectNotDetected) { return "No object found. Point at it from a little above." }
        return nil
    }
}

/// Builds a saved scan several times and joins the results, because each build has its small dents in other places.
struct ImproveView: View {
    var scan: ScanLibrary.Scan
    /// True when there is a new model.
    var finished: (Bool) -> Void
    @State private var work = ScanImprover()

    var body: some View {
        NavigationStack {
            Screen(title: "Improve \(scan.name)", note: "Every build of the same photos comes out a little different. The app makes up to 9 more and joins them, which evens out dents and shows where the scan is least certain.") {
                switch work.step {
                case .waiting: EmptyView()
                case .building(let number, let progress):
                    Panel {
                        Text("Build \(number) of \(ScanImprover.goal)").font(.headline)
                        ProgressView(value: (Double(number - 1) + progress) / Double(ScanImprover.goal))
                        Text(work.remaining ?? "The first one shows how long each takes. Keep the app open and the phone plugged in if you can.").note()
                    }
                    if number > ScanImprover.least {
                        Button("Stop here and join \(number - 1)") { work.joinNow() }.buttonStyle(WideButton())
                    }
                    Text("You can close this. Finished builds are kept, and it carries on from there next time.").note()
                case .filling(let progress):
                    Panel {
                        Text("Trying the skipped photos again").font(.headline)
                        ProgressView(value: progress)
                        Text("Some photos didn’t line up in the first model, so the app first builds it again to use more of them.").note()
                    }
                case .mending(let progress):
                    Panel {
                        Text("Bringing back a side that was cut off").font(.headline)
                        ProgressView(value: progress)
                        Text("The scan reached past its box, so the app first builds it again without the box.").note()
                    }
                case .joining:
                    Panel { HStack(spacing: 12) { ProgressView(); Text("Joining the builds") } }
                case .failed(let reason): Text(reason)
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { work.stop(); finished(false) } } }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true; work.start(scan) }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; work.stop() }
        .onChange(of: work.isDone) { _, done in if done { finished(true) } }
    }
}

@MainActor @Observable
final class ScanImprover {
    enum Step: Equatable { case waiting, filling(Double), mending(Double), building(Int, Double), joining, failed(String) }

    /// Extra builds. In a test, 10 builds together were clearly better than a typical one, and 5 were not.
    static let goal = 9
    static let least = 4

    private(set) var step = Step.waiting
    private(set) var isDone = false
    private(set) var remaining: String?
    private var task: Task<Void, Never>?
    private var endsEarly = false

    func start(_ scan: ScanLibrary.Scan) {
        guard task == nil else { return }
        task = Task { await run(scan) }
    }

    func stop() { task?.cancel() }

    /// Drops the build that is running and joins the finished ones.
    func joinNow() { endsEarly = true; build?.cancel() }
    private var build: Task<Mesh, Error>?

    private func run(_ scan: ScanLibrary.Scan) async {
        let files = FileManager.default
        do {
            if !scan.wasFilled {
                let first = try await Task.detached(priority: .userInitiated) { try Mesh.scan(at: scan.firstModel) }.value
                // The builds from before have the same gap.
                if try await ModelBuilder.mendGap(scan, first, progress: { [weak self] in self?.step = .filling($0) }) != nil { try? files.removeItem(at: scan.builds) }
            }
            if !scan.wasCut {
                let first = try await Task.detached(priority: .userInitiated) { try Mesh.scan(at: scan.firstModel) }.value
                // The builds from before were cut off as well.
                if try await ModelBuilder.mendCut(scan, first, detailed: scan.wasFilled, progress: { [weak self] in self?.step = .mending($0) }) != nil { try? files.removeItem(at: scan.builds) }
            }
            try files.createDirectory(at: scan.builds, withIntermediateDirectories: true)
            let photos = try files.contentsOfDirectory(at: scan.folder.appending(path: "Images"), includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
            var times: [TimeInterval] = []
            for number in 1...Self.goal where !endsEarly {
                let file = scan.builds.appending(path: "\(number).usdz")
                if files.fileExists(atPath: file.path) { continue }
                try Task.checkCancellation()
                step = .building(number, 0)
                let began = Date()
                // Most builds leave out every sixth photo, each time others, so that they don't all make the same mistake.
                let some = scan.folder.appending(path: "Some")
                try? files.removeItem(at: some)
                try files.createDirectory(at: some, withIntermediateDirectories: true)
                for (at, photo) in photos.enumerated() where number > 6 || at % 6 != number - 1 { try files.linkItem(at: photo, to: some.appending(path: photo.lastPathComponent)) }
                let unfinished = scan.folder.appending(path: "unfinished.usdz")
                let build = Task { try await ModelBuilder.build(some, repeating: true, detailed: scan.wasFilled, pastBox: scan.wasCut, to: unfinished) { [weak self] in self?.step = .building(number, $0) } }
                self.build = build
                do {
                    _ = try await withTaskCancellationHandler { try await build.value } onCancel: { build.cancel() }
                    try files.moveItem(at: unfinished, to: file)
                } catch {
                    if endsEarly { break }
                    throw error
                }
                times.append(Date().timeIntervalSince(began))
                print("Scan: build \(number) took \(Int(times.last!)) seconds, heat \(ProcessInfo.processInfo.thermalState.rawValue)")
                let minutes = times.reduce(0, +) / Double(times.count) * Double(Self.goal - number) / 60
                remaining = "About \(max(1, Int(minutes.rounded(.up)))) min left. Keep the app open."
            }
            try Task.checkCancellation()
            step = .joining
            let made = (1...Self.goal).map { scan.builds.appending(path: "\($0).usdz") }.filter { files.fileExists(atPath: $0.path) }
            try await Task.detached(priority: .userInitiated) {
                let first = try Mesh.scan(at: scan.firstModel)
                let (mesh, doubt) = first.blended(with: try made.map { try Mesh.scan(at: $0) })
                try PropertyListEncoder().encode(BlendedScan(mesh: mesh, doubt: doubt, builds: made.count + 1)).write(to: scan.improvedModel, options: .atomic)
            }.value
            try? files.removeItem(at: scan.folder.appending(path: "Some"))
            isDone = true
        } catch is CancellationError {
        } catch { if !Task.isCancelled { step = .failed("The app couldn’t improve this scan. Your first model is still there. Details: \(error)") } }
    }
}

/// Turns a folder of photos into a model.
@MainActor
enum ModelBuilder {
    /// `turned` is for photos where the object moved and the camera stayed put, so the background has to be ignored.
    static func build(_ folder: URL, turned: Bool = false, progress: @escaping @MainActor (Double) -> Void) async throws -> Mesh {
        try await build(folder.appending(path: "Images"), turned: turned, repeating: false, checkpoints: folder.appending(path: "Checkpoints"), to: folder.appending(path: "model.usdz"), progress: progress)
    }

    /// How much of the way around the photos in a model miss. Nil when the scan doesn't say where they were taken.
    static func blindSpot(of file: URL, _ mesh: Mesh, in folder: URL) -> BlindSpot? {
        guard let places = try? PhotoPlaces.read(for: file), let box = mesh.bounds,
              let taken = try? FileManager.default.contentsOfDirectory(at: folder.appending(path: "Images"), includingPropertiesForKeys: nil, options: .skipsHiddenFiles).count else { return nil }
        // Models are in millimeters with z pointing up, scans in meters with y pointing up.
        let middle = (box.low + box.high) / 2000
        return BlindSpot(offsets: places.values.map { $0.place - SIMD3(middle.x, middle.z, -middle.y) }, taken: taken)
    }

    /// Builds a scan again when many photos didn't line up, because the app can only guess a side that no photo shows.
    /// Nil when that isn't needed or didn't help.
    static func mendGap(_ scan: ScanLibrary.Scan, _ first: Mesh, progress: @escaping @MainActor (Double) -> Void) async throws -> Mesh? {
        guard let before = blindSpot(of: scan.firstModel, first, in: scan.folder), before.isWorthAnotherBuild else { return nil }
        let files = FileManager.default, file = scan.folder.appending(path: "filled.usdz")
        progress(0)
        do {
            let again = try await build(scan.folder.appending(path: "Images"), repeating: true, detailed: true, to: file, progress: progress)
            let after = blindSpot(of: file, again, in: scan.folder), helped = after?.isBetter(than: before) == true
            print("Scan: \(before.used) of \(before.taken) photos lined up, gap \(before.gap). Again: \(after?.used ?? 0), gap \(after?.gap ?? 360), used \(helped)")
            guard helped else { try? files.removeItem(at: file); try? files.removeItem(at: PhotoPlaces.file(for: file)); return nil }
            try replace(scan.firstModel, with: file, keeping: scan.gapModel)
            return again
        } catch {
            // The first model is still good to use.
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            print("Scan: building again for the gap failed, \(error)")
            return nil
        }
    }

    /// Puts a better model and its photo places where the first one was, which moves to `old`.
    private static func replace(_ model: URL, with better: URL, keeping old: URL) throws {
        let files = FileManager.default
        try? files.removeItem(at: old)
        try files.moveItem(at: model, to: old)
        do { try files.moveItem(at: better, to: model) } catch { try? files.moveItem(at: old, to: model); throw error }
        let places = PhotoPlaces.file(for: model)
        try? files.removeItem(at: places)
        try? files.moveItem(at: PhotoPlaces.file(for: better), to: places)
    }

    /// Builds a scan again without its box when the box cut a side off flat, and keeps the result when that helped.
    /// Nil when the scan wasn't cut off, or stays as it was.
    static func mendCut(_ scan: ScanLibrary.Scan, _ first: Mesh, detailed: Bool = false, progress: @escaping @MainActor (Double) -> Void) async throws -> Mesh? {
        guard #available(iOS 18.0, *), first.isCutOff else { return nil }
        let files = FileManager.default, file = scan.folder.appending(path: "uncut.usdz")
        progress(0)
        do {
            let whole = try await build(scan.folder.appending(path: "Images"), repeating: true, detailed: detailed, pastBox: true, to: file, progress: progress)
            let helped = first.isMended(by: whole)
            print("Scan: a side was cut off, \(first.flatCut()) of it. Without the box: \(whole.flatCut()), size \(whole.bounds?.size ?? .zero), used \(helped)")
            guard helped else { try? files.removeItem(at: file); return nil }
            try replace(scan.firstModel, with: file, keeping: scan.cutModel)
            return whole
        } catch {
            // The first model is still good to use.
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            print("Scan: building past the box failed, \(error)")
            return nil
        }
    }

    /// `repeating` starts from the photos alone, without the working files saved while scanning.
    /// Higher sensitivity was no more accurate in tests on a Mac, so it stays at normal, except where details are read from the photos afterwards.
    /// Also saves where the camera was for each photo, next to the model.
    static func build(_ images: URL, turned: Bool = false, repeating: Bool, detailed: Bool = false, pastBox: Bool = false, checkpoints: URL? = nil, to file: URL, progress: @escaping @MainActor (Double) -> Void) async throws -> Mesh {
        try? FileManager.default.removeItem(at: file)
        var settings = PhotogrammetrySession.Configuration()
        if turned {
            settings.isObjectMaskingEnabled = true
            settings.sampleOrdering = .sequential
            settings.featureSensitivity = .high
        } else if repeating {
            settings.isObjectMaskingEnabled = true
            settings.sampleOrdering = detailed ? .sequential : .unordered
            if detailed { settings.featureSensitivity = .high }
        } else {
            settings.checkpointDirectory = checkpoints
        }
        if pastBox, #available(iOS 18.0, *) { settings.ignoreBoundingBox = true }
        let work = try PhotogrammetrySession(input: images, configuration: settings)
        try? FileManager.default.removeItem(at: PhotoPlaces.file(for: file))
        try work.process(requests: turned ? [.modelFile(url: file)] : [.modelFile(url: file), .poses])
        for try await output in work.outputs {
            switch output {
            case .requestProgress(let request, let fraction): if case .modelFile = request { progress(fraction) }
            case .requestError(let request, let error):
                // The model is fine without them.
                if case .poses = request { print("Scan: no photo places, \(error)") } else { throw error }
            case .requestComplete(_, .poses(let found)):
                var places: [String: PhotoPlaces] = [:]
                for (sample, pose) in found.posesBySample { if let url = found.urlsBySample[sample] { places[url.lastPathComponent] = PhotoPlaces(place: pose.translation, turn: pose.rotation.vector) } }
                do { try PhotoPlaces.write(places, for: file) } catch { print("Scan: photo places not saved, \(error)") }
            case .invalidSample(let id, let reason): print("Scan: photo \(id) not used, \(reason)")
            case .skippedSample(let id): print("Scan: photo \(id) skipped")
            case .processingComplete: return try await Task.detached(priority: .userInitiated) { try Mesh.scan(at: file) }.value
            case .processingCancelled: throw CancellationError()
            default: break
            }
        }
        throw CancellationError()
    }

    static func words(for error: Error) -> String {
        print("Scan: building failed, \(error)")
        return "The photos didn’t line up into a model. Scan again with more light and the whole object in view. Details: \(error)"
    }
}
#endif
