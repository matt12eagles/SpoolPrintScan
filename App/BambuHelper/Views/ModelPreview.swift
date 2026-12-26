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

    struct Spot: Equatable {
        var triangle: Int
        /// Millimeters across. Nil for a tap.
        var width: Float?
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var picked: ((Spot) -> Void)?
        var tapped: ((Int, SIMD3<Float>) -> Void)?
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
            guard let picked, let start, let view = gesture.view as? SCNView else { return }
            // Measured at the depth of the spot, so it works past the model's edge too.
            let depth = view.projectPoint(start.place).z, finger = gesture.location(in: view)
            let place = view.unprojectPoint(SCNVector3(Float(finger.x), Float(finger.y), depth))
            let from = holder.simdConvertPosition(SIMD3(start.place), from: nil), to = holder.simdConvertPosition(SIMD3(place), from: nil)
            picked(Spot(triangle: start.triangle, width: max(4, (simd_distance(from, to) * 2).rounded())))
        }

        /// A drag that starts on the model sets the area. One that starts beside it turns the view.
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return picked != nil || tapped != nil }
            guard picked != nil, let view = pan.view as? SCNView else { return false }
            let now = pan.location(in: view), moved = pan.translation(in: view)
            guard let hit = hit(view, CGPoint(x: now.x - moved.x, y: now.y - moved.y)) else { return false }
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
        var shown: [ModelPart] = []
        var scanned = false
        let holder = SCNNode()
        let camera = SCNNode()
        var framed = false
        var pose: PhotoPose?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        let scene = SCNScene()
        let camera = context.coordinator.camera
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 35
        // A narrow range, so the color over a dent isn't lost in the surface under it.
        camera.camera?.zNear = 0.05
        camera.camera?.zFar = 20
        scene.rootNode.addChildNode(camera)
        scene.rootNode.addChildNode(context.coordinator.holder)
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
        context.coordinator.holder.eulerAngles.x = -.pi / 2
        view.scene = scene
        view.pointOfView = camera
        view.allowsCameraControl = true
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap))
        let drag = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.drag))
        drag.maximumNumberOfTouches = 1
        for gesture in [tap, drag] { gesture.delegate = context.coordinator; view.addGestureRecognizer(gesture) }
        // Beside the holder rather than in it, so the holder's children stay one per part.
        scene.rootNode.addChildNode(context.coordinator.mark)
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = .clear
        angle?.view = view
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let state = context.coordinator
        state.picked = picked
        state.tapped = tapped
        var shapesChanged = false
        defer {
            for (node, offset) in zip(state.holder.childNodes, offsets) { node.simdPosition = offset }
            if state.shownSpot != spot || shapesChanged {
                state.shownSpot = spot
                state.mark.simdTransform = state.holder.simdTransform
                state.show(spot, on: parts.first?.mesh)
            }
        }
        defer {
            if let pose, pose != state.pose {
                state.pose = pose
                let turn = pose.turn * .pi / 180, rise = pose.rise * .pi / 180
                state.camera.simdPosition = SIMD3(-sin(turn) * cos(rise), sin(rise), cos(turn) * cos(rise)) * 1.6
                state.camera.look(at: SCNVector3Zero, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
                view.pointOfView = state.camera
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
        state.holder.childNodes.forEach { $0.removeFromParentNode() }
        for part in parts { state.holder.addChildNode(SCNNode(geometry: Self.geometry(part, scanned: showsScannedColors))) }
        var whole = Mesh()
        for part in parts { if let bounds = part.mesh.bounds { whole.points += [bounds.low, bounds.high] } }
        guard let bounds = whole.bounds else { return }
        // Keeps the size of the whole print steady in view, and leaves the angle the person chose.
        let reach = max(1, (bounds.size * bounds.size).sum().squareRoot()) + room
        state.holder.scale = SCNVector3(1 / reach, 1 / reach, 1 / reach)
        state.holder.position = SCNVector3(-bounds.center.x / reach, -bounds.center.z / reach, bounds.center.y / reach)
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
