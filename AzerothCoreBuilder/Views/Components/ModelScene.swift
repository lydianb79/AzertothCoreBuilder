import SceneKit
import AppKit

/// Builds SceneKit scenes from ModelMesh.
enum ModelScene {
    static let alphaTest: [SCNShaderModifierEntryPoint: String] = [
        .fragment: "if (_output.color.a < 0.5) { discard_fragment(); }"
    ]

    static func node(_ mesh: ModelMesh) -> SCNNode {
        let positions = mesh.positions.map { SCNVector3($0.x, $0.y, $0.z) }
        let normals = mesh.normals.map { SCNVector3($0.x, $0.y, $0.z) }
        let uvs = mesh.uvs.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
        let sources = [SCNGeometrySource(vertices: positions), SCNGeometrySource(normals: normals), SCNGeometrySource(textureCoordinates: uvs)]
        // Opaque first, then alpha-tested, then blended (sorted by priority)
        let ordered = mesh.batches.enumerated().sorted { a, b in
            let ka = (a.element.blend >= 2 ? 2 : a.element.blend, a.element.priority, a.offset)
            let kb = (b.element.blend >= 2 ? 2 : b.element.blend, b.element.priority, b.offset)
            return ka < kb
        }.map(\.element)
        var elements: [SCNGeometryElement] = []
        var materials: [SCNMaterial] = []
        for b in merged(ordered) where !b.indices.isEmpty {
            elements.append(SCNGeometryElement(indices: b.indices, primitiveType: .triangles))
            let m = SCNMaterial()
            if let t = b.texture { m.diffuse.contents = b.blend == 0 ? BLPImage.opaque(t) : t }
            else { m.diffuse.contents = NSColor(white: 0.7, alpha: 1) }
            m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .repeat
            m.diffuse.mipFilter = .linear
            m.isDoubleSided = true
            m.lightingModel = .lambert
            switch b.blend {
            case 0: m.blendMode = .replace
            case 1: m.shaderModifiers = alphaTest
            case 2: m.blendMode = .alpha; m.writesToDepthBuffer = false
            default: m.blendMode = .add; m.writesToDepthBuffer = false
            }
            materials.append(m)
        }
        let geo = SCNGeometry(sources: sources, elements: elements)
        geo.materials = materials
        let node = SCNNode(geometry: geo)
        node.scale = SCNVector3(mesh.scale, mesh.scale, mesh.scale)
        return node
    }

    /// Joins batches that look the same (texture, blending, sides, priority) into one, keeping the draw order of
    /// their first appearance. Buildings with all their decorations had thousands of batches; as separate
    /// SceneKit elements that was slow and crashed SceneKit when such a building was freed.
    private static func merged(_ batches: [ModelMesh.Batch]) -> [ModelMesh.Batch] {
        struct Key: Hashable { let texture: ObjectIdentifier?; let blend: Int; let twoSided: Bool; let priority: Int }
        var out: [ModelMesh.Batch] = []
        var slot: [Key: Int] = [:]
        for b in batches {
            let k = Key(texture: b.texture.map(ObjectIdentifier.init), blend: b.blend, twoSided: b.twoSided, priority: b.priority)
            if let i = slot[k] { out[i].indices += b.indices } else { slot[k] = out.count; out.append(b) }
        }
        return out
    }

    /// A scene with the model standing on a subtle floor, lit, with a camera framing it.
    static func scene(_ mesh: ModelMesh) -> (SCNScene, SCNNode) {
        let scene = SCNScene()
        let model = node(mesh)
        model.name = "model"
        scene.rootNode.addChildNode(model)

        let size = (mesh.boundsMax - mesh.boundsMin) * mesh.scale
        let center = (mesh.boundsMax + mesh.boundsMin) / 2 * mesh.scale
        let radius = max(0.05, simd_length(size) / 2)

        // Floor disc
        let floor = SCNCylinder(radius: CGFloat(max(size.x, size.z) * 0.75), height: 0.001)
        floor.firstMaterial?.diffuse.contents = NSColor(white: 1, alpha: 0.06)
        floor.firstMaterial?.lightingModel = .constant
        let floorNode = SCNNode(geometry: floor)
        floorNode.position = SCNVector3(center.x, mesh.boundsMin.y * mesh.scale - 0.01, center.z)
        scene.rootNode.addChildNode(floorNode)

        // Lights
        let key = SCNNode(); key.light = SCNLight(); key.light!.type = .directional; key.light!.intensity = 900
        key.eulerAngles = SCNVector3(-0.6, 0.5, 0)
        let fill = SCNNode(); fill.light = SCNLight(); fill.light!.type = .directional; fill.light!.intensity = 350
        fill.eulerAngles = SCNVector3(-0.2, -2.4, 0)
        let ambient = SCNNode(); ambient.light = SCNLight(); ambient.light!.type = .ambient; ambient.light!.intensity = 450
        [key, fill, ambient].forEach { scene.rootNode.addChildNode($0) }

        // Camera: slightly above, three-quarter view
        let cam = SCNNode(); cam.camera = SCNCamera()
        cam.camera!.fieldOfView = 35
        cam.camera!.zNear = Double(radius) * 0.01
        cam.camera!.zFar = Double(radius) * 50
        let dist = radius / tan(Float(35.0 / 2 * .pi / 180)) * 0.95
        cam.position = SCNVector3(center.x + dist * 0.45, center.y + radius * 0.25, center.z + dist * 0.9)
        cam.look(at: SCNVector3(center.x, center.y, center.z))
        scene.rootNode.addChildNode(cam)
        return (scene, cam)
    }

    /// Renders a still image (used for tests and thumbnails). Main thread only.
    static func snapshot(_ mesh: ModelMesh, size: CGSize) -> NSImage? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let (scene, cam) = scene(mesh)
        let r = SCNRenderer(device: device, options: nil)
        r.scene = scene
        r.pointOfView = cam
        scene.background.contents = NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.15, alpha: 1)
        return r.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
    }
}
