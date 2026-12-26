import FilamentCore
import PhotosUI
import SwiftUI

/// Takes the colors from a picture of the finished model and puts them on the model. Everything happens on the iPhone.
struct PhotoColorView: View {
    let name: String
    let mesh: Mesh
    /// The maker's pictures.
    let photos: [URL]
    var done: (FileColors) -> Void
    @Environment(\.dismiss) private var dismiss

    private struct Picture: Identifiable { let id = UUID(); var image: UIImage, data: Data }
    @State private var pictures: [Picture] = []
    @State private var picked: PhotosPickerItem?
    @State private var chosen: UUID?
    @State private var cutout: PhotoCutout?
    @State private var object = 0
    @State private var shown: UIImage?
    @State private var poses: [PhotoPose] = []
    @State private var pose = 0
    @State private var most = 5
    @State private var made: (colors: FileColors, seen: Float)?
    @State private var working: Task<Void, Never>?
    @State private var status: String?
    @State private var message: String?
    @State private var loading = false
    /// The person turns the plain model to match the picture.
    @State private var turning = false
    @State private var angle = ViewAngle()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    choosePicture
                    if let status { HStack(spacing: 12) { ProgressView(); Text(status) }.frame(minHeight: 48) }
                    if let message { Text(message) }
                    if shown != nil { compare }
                }
                .padding(20)
            }
            .background(Theme.background)
            .foregroundStyle(Theme.ink)
            .navigationTitle("Color it from a photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                if turning {
                    Button("It matches the photo now") { matchByHand() }.buttonStyle(WideButton(filled: true)).padding(.horizontal, 20).padding(.vertical, 12).background(Theme.background)
                } else if let made, made.colors.hexes.count > 1, status == nil {
                    Button("Use these colors") { done(made.colors); dismiss() }.buttonStyle(WideButton(filled: true)).padding(.horizontal, 20).padding(.vertical, 12).background(Theme.background)
                }
            }
        }
        .task { await load() }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let image = await Self.small(data) else { message = "That picture couldn’t be opened."; return }
                let picture = Picture(image: image, data: data)
                pictures.insert(picture, at: 0)
                choose(picture)
            }
        }
        .onDisappear { working?.cancel() }
    }

    private var choosePicture: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pictures.isEmpty && !loading ? "Choose a picture that shows this model in the colors you want." : "Choose the picture that shows the whole model best, from the front and in its colors.").note()
            if loading { HStack(spacing: 12) { ProgressView(); Text("Getting the maker’s photos") } }
            if !pictures.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(pictures) { picture in
                            Button { choose(picture) } label: {
                                Image(uiImage: picture.image).resizable().scaledToFill().frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 10))
                                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(chosen == picture.id ? Theme.ink : .clear, lineWidth: 3))
                            }
                            .accessibilityLabel("Photo \((pictures.firstIndex { $0.id == picture.id } ?? 0) + 1)")
                            .accessibilityAddTraits(chosen == picture.id ? .isSelected : [])
                        }
                    }
                }
            }
            PhotosPicker(selection: $picked, matching: .images) { Text("Use a picture from my iPhone") }.buttonStyle(WideButton())
        }
    }

    private var compare: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if let shown {
                    Image(uiImage: shown).resizable().scaledToFit()
                        .overlay { GeometryReader { box in
                            Color.clear.contentShape(Rectangle()).onTapGesture { place in
                                guard let next = cutout?.object(at: CGPoint(x: place.x / box.size.width, y: place.y / box.size.height)), next != object else { return }
                                object = next
                                find()
                            }
                        } }
                        .frame(maxWidth: .infinity, maxHeight: 240)
                        .accessibilityLabel("The photo, with the object that is used")
                }
                ModelPreview(parts: [part], angle: angle, pose: turning ? nil : poses.indices.contains(pose) ? poses[pose] : nil).frame(maxWidth: .infinity).frame(height: 240)
                    .background(Color(hex: "#D5DCDF"), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("The model in the photo’s colors")
            }
            if let cutout, cutout.count > 1, !turning { Text("There are \(cutout.count) objects in this photo. Tap the one that is the model.").note() }
            if turning {
                Text("Turn the model on the right with your finger until it stands the way it does in the photo. It doesn’t have to be exact.").note()
                Button("Cancel") { turning = false }.buttonStyle(WideButton())
            } else if status == nil, !poses.isEmpty {
                if poses.count > 1 {
                    Text("Which one faces the same way as the photo?").font(.headline)
                    Picker("Which one faces the same way as the photo?", selection: $pose) { ForEach(poses.indices, id: \.self) { Text("\($0 + 1)").tag($0) } }.pickerStyle(.segmented)
                        .onChange(of: pose) { color() }
                }
                Button(poses.count > 1 ? "None of them, turn it myself" : "Turn it myself") { turning = true }.buttonStyle(WideButton())
                Text("On round things, such as a cup, the app often guesses the wrong side. Then turn it yourself.").note()
                Stepper("At most \(most) colors", value: $most, in: 2...8).onChange(of: most) { color() }
                if let made {
                    HStack(spacing: 8) { ForEach(made.colors.hexes, id: \.self) { ColorDot(hex: $0, size: 28) } }
                    Text(made.colors.hexes.count > 1 ? "The photo shows about \(Int((made.seen * 100).rounded()))% of the surface. The rest is a guess, so turn the model and check its back. You can fix spots afterwards with Tap to paint." : "The app sees only one color here. Try another picture.").note()
                }
            }
        }
    }

    private var part: ModelPart {
        var part = ModelPart(name: name, mesh: mesh, colorName: "Gray", hex: "#B4BBBE")
        if let made, !turning, made.colors.faces.count == mesh.triangles.count { part.paint = Paint(areas: made.colors.faces, rolls: made.colors.hexes.map { Paint.Roll(colorName: $0, hex: $0) }) }
        return part
    }

    nonisolated private static func small(_ data: Data) async -> UIImage? { PhotoCutout.image(data, side: 300).map { UIImage(cgImage: $0) } }

    private func load() async {
        guard pictures.isEmpty, !photos.isEmpty, let site = Thingiverse.saved else { return }
        loading = true
        defer { loading = false }
        for url in photos.prefix(8) {
            guard let data = try? await site.photo(at: url), let image = await Self.small(data) else { continue }
            guard !Task.isCancelled else { return }
            pictures.append(Picture(image: image, data: data))
        }
        if pictures.isEmpty { message = "The maker’s photos couldn’t be loaded. You can use a picture from your iPhone." }
    }

    private func choose(_ picture: Picture) {
        chosen = picture.id
        cutout = nil; shown = nil; object = 0
        reset()
        status = "Finding the model in the photo"
        working = Task {
            let found = await Task.detached(priority: .userInitiated) { PhotoCutout.image(picture.data).flatMap { PhotoCutout($0) } }.value
            guard !Task.isCancelled else { return }
            status = nil
            guard let found else { message = "The app can’t tell the model from its background here. Try a picture with a plain background."; return }
            cutout = found
            find()
        }
    }

    private func reset() {
        working?.cancel()
        poses = []; pose = 0; made = nil; message = nil; status = nil; turning = false
    }

    /// Looks for the angles the photo could be taken from.
    private func find() {
        reset()
        guard let cutout else { return }
        let object = object, mesh = mesh
        status = "Comparing angles"
        working = Task {
            let (picture, found) = await Task.detached(priority: .userInitiated) { () -> (UIImage?, [PhotoPose]) in
                (cutout.picture(of: object), cutout.photo(of: object).flatMap { PhotoFinder(mesh, $0) }?.poses() ?? [])
            }.value
            guard !Task.isCancelled else { return }
            shown = picture
            status = nil
            guard let best = found.first else { message = "This object is too small in the photo. Try another picture."; return }
            poses = found
            if best.match < 0.8 { message = "The model’s outline doesn’t fit this photo well. That happens when the photo shows other parts too, or when the file is laid out in pieces. Compare the two, or try another photo." }
            color()
        }
    }

    private func color() {
        guard let cutout, poses.indices.contains(pose) else { return }
        working?.cancel()
        let object = object, mesh = mesh, view = poses[pose], most = most
        status = "Putting the colors on"
        working = Task {
            let result = await Task.detached(priority: .userInitiated) { cutout.photo(of: object).flatMap { FileColors.from($0, on: mesh, pose: view, most: most) } }.value
            guard !Task.isCancelled else { return }
            status = nil
            made = result
            if result == nil { message = "The colors couldn’t be placed from this angle. Try another one." }
        }
    }

    private func matchByHand() {
        guard let cutout, let start = angle.pose else { return }
        let object = object, mesh = mesh
        turning = false
        message = nil
        status = "Lining it up"
        working?.cancel()
        working = Task {
            let found = await Task.detached(priority: .userInitiated) { cutout.photo(of: object).flatMap { PhotoFinder(mesh, $0) }?.pose(near: start) }.value
            guard !Task.isCancelled else { return }
            status = nil
            guard let found else { return }
            poses = [found]
            pose = 0
            color()
        }
    }
}
