import FilamentCore
import SceneKit
import SwiftUI

/// The angle a preview shows its model from.
@MainActor final class ViewAngle {
    fileprivate weak var view: SCNView?
    /// The angle now, in the terms that photos are matched with.
    var pose: PhotoPose? {
        guard let camera = view?.pointOfView?.presentation else { return nil }
        // Print models have z pointing up and SceneKit has y.
        func model(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, -v.z, v.y) }
        let away = model(camera.simdWorldFront), up = model(camera.simdWorldUp)
        let turn = atan2(away.x, away.y), rise = -asin(max(-1, min(1, away.z)))
        let across = SIMD3(cos(turn), -sin(turn), 0), level = SIMD3(sin(turn) * sin(rise), cos(turn) * sin(rise), cos(rise))
        var pose = PhotoPose(turn: turn * 180 / .pi, rise: rise * 180 / .pi)
        pose.roll = max(-25, min(25, atan2(-simd_dot(up, across), simd_dot(up, level)) * 180 / .pi))
        return pose
    }
}

private extension simd_quatf { static let upright = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }

/// A model you can turn with a finger.
struct ModelPreview: UIViewRepresentable {
    var parts: [ModelPart]
    /// Paints a scan with the colors the camera saw.
    var showsScannedColors = false
    /// Moves each part away from its place, in millimeters.
    var offsets: [SIMD3<Float>] = []
    /// Leaves this many millimeters around the model for moved parts.
    var room: Float = 0
    /// Marked on the first part.
    var spot: Spot?
    /// Called when the person taps the first part, or drags from a point on it to set how wide the area is.
    var picked: ((Spot) -> Void)?

    /// Called with a triangle of the first part when the person taps it. Dragging still turns the model.
    /// Also gets the place, in the model's millimeters.
    var tapped: ((Int, SIMD3<Float>) -> Void)?

    /// Tells which way the person turned the model.
    var angle: ViewAngle?
    /// Turns the model to this angle whenever it changes. The person can still turn it.
    var pose: PhotoPose?

    /// Shows a see-through build plate of this size under the model, in millimeters.
    var plate: SIMD2<Float>?
    /// Keeps the plate still and in view, so the model can turn on it.
    var turning = false
    /// Turns the model on the plate while the person drags a slider. The axis is as in `Turn`.
    var lean: Lean?
    /// Called when the person lets go after turning the model with a finger. It stays turned until its new shape comes in.
    var turned: ((Turn) -> Void)?

    struct Lean: Equatable {
        var axis: Int
        var degrees: Float
    }

    struct Spot: Equatable {
        var triangle: Int
        /// Millimeters across. Nil for a tap.
        var width: Float?
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var picked: ((Spot) -> Void)?
        var tapped: ((Int, SIMD3<Float>) -> Void)?
        var turned: ((Turn) -> Void)?
        var shownSpot: Spot?
        let mark = SCNNode()
        private var start: (triangle: Int, place: SCNVector3)?

        /// The model's triangle under a finger, unless its base or text is in front.
        private func hit(_ view: SCNView, _ point: CGPoint) -> SCNHitTestResult? {
            let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue, .rootNode: holder])
            return hits.first.flatMap { $0.node === holder.childNodes.first ? $0 : nil }
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView, let hit = hit(view, gesture.location(in: view)) else { return }
            if let tapped {
                // Each color is a list of triangles of its own, so count to the right one.
                let place = SIMD3<Float>(hit.localCoordinates)
                guard let areas = shown.first?.paint?.areas else { return tapped(hit.faceIndex, place) }
                var left = hit.faceIndex
                for (triangle, area) in areas.enumerated() where Int(area) == hit.geometryIndex {
                    if left == 0 { return tapped(triangle, place) }
                    left -= 1
                }
                return
            }
            guard let picked else { return }
            picked(Spot(triangle: hit.faceIndex))
        }

        @objc func drag(_ gesture: UIPanGestureRecognizer) {
            if turning {
                guard let view = gesture.view as? SCNView, let eye = view.pointOfView?.presentation else { return }
                let moved = gesture.translation(in: view)
                gesture.setTranslation(.zero, in: view)
                turn(right: Float(moved.x), down: Float(moved.y), seenFrom: eye)
                switch gesture.state {
                case .ended: letGo()
                case .cancelled, .failed: byHand = .upright; place()
                default: break
                }
                return
            }
            guard let picked, let start, let view = gesture.view as? SCNView else { return }
            // Measured at the depth of the spot, so it works past the model's edge too.
            let depth = view.projectPoint(start.place).z, finger = gesture.location(in: view)
            let place = view.unprojectPoint(SCNVector3(Float(finger.x), Float(finger.y), depth))
            let from = holder.simdConvertPosition(SIMD3(start.place), from: nil), to = holder.simdConvertPosition(SIMD3(place), from: nil)
            picked(Spot(triangle: start.triangle, width: max(4, (simd_distance(from, to) * 2).rounded())))
        }

        /// Rolls the model under the finger, whichever way the person looks at it.
        func turn(right: Float, down: Float, seenFrom eye: SCNNode) {
            let far = (right * right + down * down).squareRoot()
            guard far > 0 else { return }
            let axis = holder.simdOrientation.inverse.act(eye.simdWorldRight * down + eye.simdWorldUp * right)
            // Across the width of the picture is about half a turn.
            byHand = (simd_quatf(angle: far * .pi / 340, axis: simd_normalize(axis)) * byHand).normalized
            place()
        }

        private func letGo() {
            let turn = byHand.angle > .pi ? simd_quatf(angle: 2 * .pi - byHand.angle, axis: -byHand.axis) : byHand
            guard turn.angle > 0.01, let turned else { byHand = .upright; return place() }
            turned(Turn(around: turn.axis, degrees: turn.angle * 180 / .pi))
        }

        /// A drag that starts on the model turns it or sets the area. One that starts beside it turns the view.
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return picked != nil || tapped != nil }
            guard picked != nil || turned != nil, let view = pan.view as? SCNView else { return false }
            let now = pan.location(in: view), moved = pan.translation(in: view)
            let from = CGPoint(x: now.x - moved.x, y: now.y - moved.y)
            // Close to the model is good enough, because small ones are hard to hit.
            if turned != nil { return [(0, 0), (22, 0), (-22, 0), (0, 22), (0, -22)].contains { hit(view, CGPoint(x: from.x + $0.0, y: from.y + $0.1)) != nil } }
            guard let hit = hit(view, from) else { return false }
            start = (hit.faceIndex, hit.worldCoordinates)
            return true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            gesture is UIPanGestureRecognizer && other is UIPanGestureRecognizer
        }

        /// Colors the area and lays a measuring bar across it.
        func show(_ spot: Spot?, on mesh: Mesh?) {
            mark.childNodes.forEach { $0.removeFromParentNode() }
            let skin = holder.childNodes.first?.geometry?.firstMaterial
            skin?.setValue(Float(0), forKey: "spotRadius")
            guard let spot, let width = spot.width, let mesh, mesh.triangles.indices.contains(spot.triangle) else { return }
            let t = mesh.triangles[spot.triangle], thick = CGFloat(max(0.6, width / 28))
            let bar = SCNNode()
            for (x, wide, tall) in [(CGFloat(0), CGFloat(width), thick), (-CGFloat(width) / 2, thick, thick * 6), (CGFloat(width) / 2, thick, thick * 6)] {
                let piece = SCNNode(geometry: SCNPlane(width: wide, height: tall))
                piece.geometry?.firstMaterial = Self.flat(.black)
                piece.geometry?.firstMaterial?.readsFromDepthBuffer = false
                piece.position.x = Float(x)
                piece.renderingOrder = 10
                bar.addChildNode(piece)
            }
            bar.simdPosition = (mesh.points[Int(t.x)] + mesh.points[Int(t.y)] + mesh.points[Int(t.z)]) / 3
            let middle = holder.simdConvertPosition(bar.simdPosition, to: nil)
            skin?.setValue(NSValue(scnVector3: SCNVector3(middle)), forKey: "spotCenter")
            skin?.setValue(width / 2 * holder.scale.x, forKey: "spotRadius")
            bar.constraints = [SCNBillboardConstraint()]
            mark.addChildNode(bar)
        }

        private static func flat(_ color: UIColor) -> SCNMaterial {
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = color
            material.isDoubleSided = true
            material.writesToDepthBuffer = false
            return material
        }
        let plate = SCNNode()
        var plateSize: SIMD2<Float>?
        var shown: [ModelPart] = []
        var scanned = false
        let holder = SCNNode()
        let camera = SCNNode()
        var framed = false
        var pose: PhotoPose?
        var turning = false
        var lean: Lean?
        var offsets: [SIMD3<Float>] = []
        /// How far the person turned the model with a finger since its shape last changed.
        var byHand = simd_quatf.upright

        /// Sets the size of the model in the picture. It stays the same however the model is turned.
        func frame(room: Float) {
            guard let bounds = Self.bounds(of: shown) else { return }
            var reach = max(1, (bounds.size * bounds.size).sum().squareRoot()) + room
            holder.simdPosition = SIMD3(-bounds.center.x, -bounds.center.z, bounds.center.y) / reach
            if turning, let points = shown.first?.mesh.points, !points.isEmpty {
                let middle = points.reduce(.zero, +) / Float(points.count)
                let radius = points.reduce(0) { max($0, simd_distance_squared($1, middle)) }.squareRoot()
                // Small models leave some of the plate in view, so it can be recognized.
                reach = max(1, radius * 2.4, (plateSize?.max() ?? 0) * 0.7)
                holder.simdPosition = SIMD3(0, -0.85 * radius / reach, 0)
            }
            holder.simdScale = SIMD3(repeating: 1 / reach)
        }

        /// Puts each part where it belongs. While turning, the model always rests on the plate, in the middle.
        func place() {
            var turn = simd_quatf.upright, shift = SIMD3<Float>.zero
            if turning, let points = shown.first?.mesh.points, !points.isEmpty {
                var axis = SIMD3<Float>.zero
                axis[lean?.axis ?? 0] = 1
                turn = simd_quatf(angle: (lean?.degrees ?? 0) * .pi / 180, axis: axis) * byHand
                let m = simd_float3x3(turn)
                var low = SIMD3<Float>(repeating: .infinity), high = -low
                for point in points { let p = m * point; low = simd_min(low, p); high = simd_max(high, p) }
                shift = -SIMD3((low.x + high.x) / 2, (low.y + high.y) / 2, low.z)
            }
            for (index, node) in holder.childNodes.enumerated() {
                node.simdOrientation = turn
                node.simdPosition = shift + (offsets.indices.contains(index) ? offsets[index] : .zero)
            }
            plate.simdTransform = holder.simdTransform
            // A hair lower, so it doesn't flicker through the bottom of the model.
            if turning { plate.childNodes.first?.simdPosition = SIMD3(0, 0, -0.2) }
            else if let bounds = Self.bounds(of: shown) { plate.childNodes.first?.simdPosition = SIMD3(bounds.center.x, bounds.center.y, bounds.low.z - 0.2) }
        }

        private static func bounds(of parts: [ModelPart]) -> (low: SIMD3<Float>, high: SIMD3<Float>, center: SIMD3<Float>, size: SIMD3<Float>)? {
            var whole = Mesh()
            for part in parts { if let bounds = part.mesh.bounds { whole.points += [bounds.low, bounds.high] } }
            return whole.bounds.map { ($0.low, $0.high, $0.center, $0.size) }
        }

        /// It lies outside the holder, so taps go through it, also from below.
        func showPlate(_ size: SIMD2<Float>?) {
            plate.isHidden = size == nil
            guard let size, plateSize != size else { return }
            plateSize = size
            plate.childNodes.forEach { $0.removeFromParentNode() }
            let sheet = SCNNode(geometry: SCNPlane(width: CGFloat(size.x), height: CGFloat(size.y)))
            let look = Self.flat(.white)
            look.diffuse.contents = Self.square
            look.diffuse.wrapS = .repeat
            look.diffuse.wrapT = .repeat
            look.diffuse.mipFilter = .linear
            look.diffuse.maxAnisotropy = 8
            look.diffuse.contentsTransform = SCNMatrix4MakeScale(size.x / 20, size.y / 20, 1)
            sheet.geometry?.firstMaterial = look
            let rim = Self.flat(UIColor(red: 0.16, green: 0.24, blue: 0.28, alpha: 0.85)), wide = CGFloat(1.6)
            for side in [Float(-1), 1] {
                for (shape, place) in [(SCNPlane(width: CGFloat(size.x) + wide, height: wide), SIMD3(0, side * size.y / 2, 0)),
                                       (SCNPlane(width: wide, height: CGFloat(size.y) + wide), SIMD3(side * size.x / 2, 0, 0))] {
                    shape.firstMaterial = rim
                    let edge = SCNNode(geometry: shape)
                    edge.simdPosition = place
                    edge.renderingOrder = 2
                    sheet.addChildNode(edge)
                }
            }
            sheet.renderingOrder = 1
            plate.addChildNode(sheet)
        }

        /// 20 mm of the plate.
        private static let square = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            UIColor(red: 0.2, green: 0.32, blue: 0.38, alpha: 0.3).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            UIColor(red: 0.16, green: 0.24, blue: 0.28, alpha: 0.45).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 2))
            context.fill(CGRect(x: 0, y: 2, width: 2, height: 62))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = Self.scene(context.coordinator)
        view.pointOfView = context.coordinator.camera
        view.allowsCameraControl = true
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap))
        let drag = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.drag))
        drag.maximumNumberOfTouches = 1
        for gesture in [tap, drag] { gesture.delegate = context.coordinator; view.addGestureRecognizer(gesture) }
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .clear
        angle?.view = view
        return view
    }

    static func scene(_ state: Coordinator) -> SCNScene {
        let scene = SCNScene()
        let camera = state.camera
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 35
        // A narrow range, so the color over a dent isn't lost in the surface under it.
        camera.camera?.zNear = 0.05
        camera.camera?.zFar = 20
        scene.rootNode.addChildNode(camera)
        scene.rootNode.addChildNode(state.holder)
        let sky = SCNNode()
        sky.light = SCNLight()
        sky.light?.type = .ambient
        sky.light?.intensity = 450
        scene.rootNode.addChildNode(sky)
        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 750
        sun.eulerAngles = SCNVector3(-0.9, -0.5, 0)
        scene.rootNode.addChildNode(sun)
        // Print models have z pointing up and SceneKit has y.
        state.holder.eulerAngles.x = -.pi / 2
        // Beside the holder rather than in it, so the holder's children stay one per part.
        scene.rootNode.addChildNode(state.mark)
        scene.rootNode.addChildNode(state.plate)
        return scene
    }

    func updateUIView(_ view: SCNView, context: Context) {
        refresh(context.coordinator)
        let state = context.coordinator
        if let pose, pose != state.pose {
            state.pose = pose
            let turn = pose.turn * .pi / 180, rise = pose.rise * .pi / 180
            state.camera.simdPosition = SIMD3(-sin(turn) * cos(rise), sin(rise), cos(turn) * cos(rise)) * 1.6
            state.camera.look(at: SCNVector3Zero, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
            view.pointOfView = state.camera
        }
    }

    func refresh(_ state: Coordinator) {
        state.picked = picked
        state.tapped = tapped
        state.turned = turned
        state.lean = lean
        state.offsets = offsets
        let framesAgain = turning != state.turning || plate != nil && plate != state.plateSize
        if turning != state.turning { state.byHand = .upright }
        state.turning = turning
        state.showPlate(plate)
        var shapesChanged = false
        defer {
            if shapesChanged || framesAgain { state.frame(room: room) }
            state.place()
            if state.shownSpot != spot || shapesChanged {
                state.shownSpot = spot
                state.mark.simdTransform = state.holder.simdTransform
                state.show(spot, on: parts.first?.mesh)
            }
        }
        guard parts != state.shown || showsScannedColors != state.scanned else { return }
        let sameShapes = parts.map(\.mesh) == state.shown.map(\.mesh) && parts.map(\.paint?.areas) == state.shown.map(\.paint?.areas) && showsScannedColors == state.scanned
        state.shown = parts
        state.scanned = showsScannedColors
        if sameShapes {
            for (node, part) in zip(state.holder.childNodes, parts) where !(showsScannedColors && !part.mesh.colors.isEmpty) { Self.recolor(node.geometry, part) }
            return
        }
        shapesChanged = true
        state.byHand = .upright
        state.holder.childNodes.forEach { $0.removeFromParentNode() }
        for part in parts { state.holder.addChildNode(SCNNode(geometry: Self.geometry(part, scanned: showsScannedColors))) }
        if !state.framed {
            state.framed = true
            state.camera.position = SCNVector3(0.42, 0.58, 1.38)
            state.camera.look(at: SCNVector3Zero)
        }
    }

    /// Colors the surface near the marked spot blue, with a solid rim.
    private static let spotShader = """
    #pragma arguments
    float3 spotCenter;
    float spotRadius;
    #pragma body
    float3 spotPlace = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    float spotReach = distance(spotPlace, spotCenter);
    if (spotReach < spotRadius) {
        _output.color.rgb = mix(_output.color.rgb, float3(0.0, 0.2, 1.0), spotReach > spotRadius * 0.92 ? 0.9 : 0.5);
    }
    """

    /// Lifts the darkest colors a little, because pure black shows no edges.
    private static func paint(_ hex: String) -> UIColor {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(Color(hex: hex)).getRed(&red, green: &green, blue: &blue, alpha: nil)
        return UIColor(red: 0.16 + 0.84 * red, green: 0.16 + 0.84 * green, blue: 0.16 + 0.84 * blue, alpha: 1)
    }

    /// One material for each roll the part prints in.
    private static func recolor(_ geometry: SCNGeometry?, _ part: ModelPart) {
        let hexes = part.paint?.rolls.map(\.hex) ?? [part.hex]
        for (material, hex) in zip(geometry?.materials ?? [], hexes) { material.diffuse.contents = paint(hex) }
    }

    private static func geometry(_ part: ModelPart, scanned: Bool) -> SCNGeometry {
        let mesh = part.mesh
        let faces = mesh.triangles.map { t -> SIMD3<Float> in
            let a = mesh.points[Int(t.x)], normal = simd_cross(mesh.points[Int(t.y)] - a, mesh.points[Int(t.z)] - a)
            let length = simd_length(normal)
            return length > 0 ? normal / length : .zero
        }
        var around = [[Int32]](repeating: [], count: mesh.points.count)
        for (face, t) in mesh.triangles.enumerated() { for corner in 0..<3 { around[Int(t[corner])].append(Int32(face)) } }

        // Gentle bends are shaded as curves. Sharper ones, over about 40 degrees, stay edges.
        var corners: [SCNVector3] = [], normals: [SCNVector3] = [], colors: [SIMD3<Float>] = []
        corners.reserveCapacity(mesh.triangles.count * 3)
        normals.reserveCapacity(mesh.triangles.count * 3)
        let paints = scanned && mesh.colors.count == mesh.points.count
        for (face, t) in mesh.triangles.enumerated() {
            for corner in 0..<3 {
                let point = Int(t[corner])
                var normal = SIMD3<Float>.zero
                for other in around[point] where simd_dot(faces[Int(other)], faces[face]) > 0.76 { normal += faces[Int(other)] }
                corners.append(SCNVector3(mesh.points[point]))
                normals.append(SCNVector3(simd_length(normal) > 0 ? simd_normalize(normal) : faces[face]))
                // SceneKit expects linear light in vertex colors.
                if paints { let c = SIMD3<Float>(mesh.colors[point]) / 255; colors.append(SIMD3(pow(c.x, 2.2), pow(c.y, 2.2), pow(c.z, 2.2))) }
            }
        }
        var sources = [SCNGeometrySource(vertices: corners), SCNGeometrySource(normals: normals)]
        if paints {
            let data = colors.withUnsafeBytes { Data($0) }
            sources.append(SCNGeometrySource(data: data, semantic: .color, vectorCount: colors.count, usesFloatComponents: true, componentsPerVector: 3,
                                             bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride))
        }
        if let print = part.paint, print.areas.count == mesh.triangles.count {
            var lists = [[Int32]](repeating: [], count: print.rolls.count)
            for (face, area) in print.areas.enumerated() { for corner in 0..<3 { lists[Int(area)].append(Int32(face * 3 + corner)) } }
            // SceneKit needs something in every list. A triangle without size stays invisible.
            for index in lists.indices where lists[index].isEmpty { lists[index] = [0, 0, 0] }
            let geometry = SCNGeometry(sources: sources, elements: lists.map { SCNGeometryElement(indices: $0, primitiveType: .triangles) })
            geometry.materials = lists.map { _ in
                let material = SCNMaterial()
                material.lightingModel = .lambert
                material.isDoubleSided = true
                return material
            }
            recolor(geometry, part)
            return geometry
        }
        let geometry = SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: (0..<Int32(corners.count)).map { $0 }, primitiveType: .triangles)])
        geometry.firstMaterial?.diffuse.contents = paints ? UIColor.white : paint(part.hex)
        geometry.firstMaterial?.lightingModel = .lambert
        geometry.firstMaterial?.shaderModifiers = [.fragment: spotShader]
        geometry.firstMaterial?.setValue(NSValue(scnVector3: SCNVector3Zero), forKey: "spotCenter")
        geometry.firstMaterial?.setValue(Float(0), forKey: "spotRadius")
        geometry.firstMaterial?.isDoubleSided = true
        return geometry
    }
}
