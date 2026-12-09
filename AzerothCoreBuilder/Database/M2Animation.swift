import Foundation
import simd

/// Bones, animations and skinning data for an M2 model (WotLK, version 264).
/// Everything is evaluated in M2 space (X forward, Y left, Z up) and converted to scene space at the end.
final class Skeleton: @unchecked Sendable {
    struct Sequence: Identifiable, Hashable {
        let index: Int
        let id: Int
        let variation: Int
        let duration: Int
        let name: String
        let embedded: Bool
        var label: String { variation > 0 ? "\(name) \(variation + 1)" : name }
    }

    struct Track<T> {
        let interpolation: Int
        let globalSequence: Int
        let header: Int   // offset of the M2Track in the model file
    }

    struct Bone {
        let parent: Int
        let pivot: SIMD3<Float>
        let translation: Track<SIMD3<Float>>
        let rotation: Track<simd_quatf>
        let scale: Track<SIMD3<Float>>
    }

    /// Key frames of one track for one sequence.
    struct Keys<T> { var times: [UInt32] = []; var values: [T] = [] }
    struct BoneKeys { var t = Keys<SIMD3<Float>>(); var r = Keys<simd_quatf>(); var s = Keys<SIMD3<Float>>() }

    let model: Data
    let path: String
    let bones: [Bone]
    let sequences: [Sequence]
    let globalDurations: [UInt32]
    private let readFile: (String) -> Data?

    // Skinning data in M2 space, one entry per mesh vertex (including attached items).
    var bindPositions: [SIMD3<Float>] = []
    var bindNormals: [SIMD3<Float>] = []
    var boneIndices: [SIMD4<UInt16>] = []
    var weights: [SIMD4<Float>] = []
    var attachmentBones: [Int: Int] = [:]

    private var keyCache: [Int: [BoneKeys]] = [:]
    private var globalKeys: [BoneKeys]?
    private let lock = NSLock()

    init?(model d: Data, path: String, readFile: @escaping (String) -> Data?) {
        self.model = d
        self.path = path
        self.readFile = readFile
        func arr(_ o: Int) -> (Int, Int) { (Int(d.u32(o)), Int(d.u32(o + 4))) }
        let (bn, bo) = arr(0x2C)
        guard bn > 0, bn < 1000, bo + bn * 88 <= d.count else { return nil }
        bones = (0..<bn).map { i in
            let o = bo + i * 88
            return Bone(parent: Int(Int16(bitPattern: d.u16(o + 8))),
                        pivot: SIMD3(d.f32(o + 76), d.f32(o + 80), d.f32(o + 84)),
                        translation: Track(interpolation: Int(d.u16(o + 16)), globalSequence: Int(Int16(bitPattern: d.u16(o + 18))), header: o + 16),
                        rotation: Track(interpolation: Int(d.u16(o + 36)), globalSequence: Int(Int16(bitPattern: d.u16(o + 38))), header: o + 36),
                        scale: Track(interpolation: Int(d.u16(o + 56)), globalSequence: Int(Int16(bitPattern: d.u16(o + 58))), header: o + 56))
        }
        let (gn, go) = arr(0x14)
        globalDurations = (0..<min(gn, 512)).map { d.u32(go + $0 * 4) }
        let (sn, so) = arr(0x1C)
        let names = AnimationNames.shared.names(readFile)
        var seqs: [Sequence] = []
        for i in 0..<min(sn, 2000) {
            let o = so + i * 64
            guard o + 64 <= d.count else { break }
            let id = Int(d.u16(o))
            seqs.append(Sequence(index: i, id: id, variation: Int(d.u16(o + 2)), duration: Int(d.u32(o + 4)),
                                 name: names[id] ?? "Animation \(id)", embedded: d.u32(o + 12) & 0x20 != 0))
        }
        sequences = seqs
        // Per-vertex weights from the model's vertex table
        let (vn, vo) = arr(0x3C)
        for i in 0..<vn {
            let o = vo + i * 48
            bindPositions.append(SIMD3(d.f32(o), d.f32(o + 4), d.f32(o + 8)))
            bindNormals.append(SIMD3(d.f32(o + 20), d.f32(o + 24), d.f32(o + 28)))
            weights.append(SIMD4(Float(d[o + 12]), Float(d[o + 13]), Float(d[o + 14]), Float(d[o + 15])) / 255)
            boneIndices.append(SIMD4(UInt16(d[o + 16]), UInt16(d[o + 17]), UInt16(d[o + 18]), UInt16(d[o + 19])))
        }
        let (an, ao) = arr(0xF0)
        if an < 256 { for i in 0..<an { attachmentBones[Int(d.u32(ao + i * 40))] = Int(d.u16(ao + i * 40 + 4)) } }
    }

    /// The sequences worth offering: first variation of each animation, embedded or with its .anim file present.
    var playable: [Sequence] {
        var seen = Set<Int>()
        return sequences.filter { s in
            guard s.duration > 0, seen.insert(s.id).inserted else { return false }
            return s.embedded || readFile(animPath(s)) != nil
        }
    }

    private func animPath(_ s: Sequence) -> String {
        String(path.dropLast(3)) + String(format: "%04d-%02d.anim", s.id, s.variation)
    }

    /// Appends vertices of an attached item, rigidly bound to `bone`.
    func appendRigid(positions: [SIMD3<Float>], normals: [SIMD3<Float>], bone: Int) {
        bindPositions += positions
        bindNormals += normals
        boneIndices += Array(repeating: SIMD4(UInt16(bone), 0, 0, 0), count: positions.count)
        weights += Array(repeating: SIMD4(1, 0, 0, 0), count: positions.count)
    }

    // MARK: Key frames

    private func keys<T>(_ track: Track<T>, sequence: Int, source: Data, decode: (Data, Int) -> T, stride: Int) -> Keys<T> {
        let d = model
        let tCount = Int(d.u32(track.header + 4)), tOff = Int(d.u32(track.header + 8))
        let vCount = Int(d.u32(track.header + 12)), vOff = Int(d.u32(track.header + 16))
        guard sequence < tCount, sequence < vCount else { return Keys() }
        let tn = Int(d.u32(tOff + sequence * 8)), to = Int(d.u32(tOff + sequence * 8 + 4))
        let vn = Int(d.u32(vOff + sequence * 8)), vo = Int(d.u32(vOff + sequence * 8 + 4))
        let n = min(tn, vn)
        guard n > 0, to + n * 4 <= source.count, vo + n * stride <= source.count else { return Keys() }
        var k = Keys<T>()
        k.times = (0..<n).map { source.u32(to + $0 * 4) }
        k.values = (0..<n).map { decode(source, vo + $0 * stride) }
        return k
    }

    private static func vec(_ d: Data, _ o: Int) -> SIMD3<Float> { SIMD3(d.f32(o), d.f32(o + 4), d.f32(o + 8)) }
    private static func quat(_ d: Data, _ o: Int) -> simd_quatf {
        func c(_ v: UInt16) -> Float { let s = Int16(bitPattern: v); return Float(s < 0 ? Int(s) + 32768 : Int(s) - 32767) / 32767 }
        let q = simd_quatf(ix: c(d.u16(o)), iy: c(d.u16(o + 2)), iz: c(d.u16(o + 4)), r: c(d.u16(o + 6)))
        return simd_length(q.vector) > 0 ? simd_normalize(q) : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    }

    private func loadKeys(_ seq: Sequence) -> [BoneKeys] {
        lock.lock()
        if let c = keyCache[seq.index] { lock.unlock(); return c }
        lock.unlock()
        let source = seq.embedded ? model : (readFile(animPath(seq)) ?? Data())
        let out = bones.map { b -> BoneKeys in
            var k = BoneKeys()
            if b.translation.globalSequence < 0 { k.t = keys(b.translation, sequence: seq.index, source: source, decode: Self.vec, stride: 12) }
            if b.rotation.globalSequence < 0 { k.r = keys(b.rotation, sequence: seq.index, source: source, decode: Self.quat, stride: 8) }
            if b.scale.globalSequence < 0 { k.s = keys(b.scale, sequence: seq.index, source: source, decode: Self.vec, stride: 12) }
            return k
        }
        lock.lock(); keyCache[seq.index] = out; lock.unlock()
        return out
    }

    /// Tracks driven by global sequences (looping effects) always read animation slot 0 from the model.
    private func loadGlobalKeys() -> [BoneKeys] {
        lock.lock()
        if let g = globalKeys { lock.unlock(); return g }
        lock.unlock()
        let out = bones.map { b -> BoneKeys in
            var k = BoneKeys()
            if b.translation.globalSequence >= 0 { k.t = keys(b.translation, sequence: 0, source: model, decode: Self.vec, stride: 12) }
            if b.rotation.globalSequence >= 0 { k.r = keys(b.rotation, sequence: 0, source: model, decode: Self.quat, stride: 8) }
            if b.scale.globalSequence >= 0 { k.s = keys(b.scale, sequence: 0, source: model, decode: Self.vec, stride: 12) }
            return k
        }
        lock.lock(); globalKeys = out; lock.unlock()
        return out
    }

    private static func sample<T>(_ k: Keys<T>, _ t: UInt32, interpolation: Int, lerp: (T, T, Float) -> T) -> T? {
        guard let first = k.times.first else { return nil }
        if k.times.count == 1 || t <= first { return k.values[0] }
        if t >= k.times.last! { return k.values.last! }
        var lo = 0, hi = k.times.count - 1
        while hi - lo > 1 { let mid = (lo + hi) / 2; if k.times[mid] <= t { lo = mid } else { hi = mid } }
        if interpolation == 0 { return k.values[lo] }
        let span = Float(k.times[hi] - k.times[lo])
        return lerp(k.values[lo], k.values[hi], span > 0 ? Float(t - k.times[lo]) / span : 0)
    }

    // MARK: Pose & skinning

    /// Bone matrices (M2 space) for a sequence at a time in milliseconds.
    func pose(_ seq: Sequence, timeMs: Double) -> [simd_float4x4] {
        let keysAll = loadKeys(seq)
        let global = loadGlobalKeys()
        let t = UInt32(seq.duration > 0 ? timeMs.truncatingRemainder(dividingBy: Double(seq.duration)) : 0)
        var mats = [simd_float4x4](repeating: matrix_identity_float4x4, count: bones.count)
        for (i, b) in bones.enumerated() {
            func time(_ g: Int) -> UInt32 {
                guard g >= 0, g < globalDurations.count, globalDurations[g] > 0 else { return t }
                return UInt32(timeMs.truncatingRemainder(dividingBy: Double(globalDurations[g])))
            }
            let kt = b.translation.globalSequence >= 0 ? global[i].t : keysAll[i].t
            let kr = b.rotation.globalSequence >= 0 ? global[i].r : keysAll[i].r
            let ks = b.scale.globalSequence >= 0 ? global[i].s : keysAll[i].s
            let tr = Self.sample(kt, time(b.translation.globalSequence), interpolation: b.translation.interpolation) { simd_mix($0, $1, SIMD3(repeating: $2)) }
            let rot = Self.sample(kr, time(b.rotation.globalSequence), interpolation: b.rotation.interpolation) { simd_slerp($0, $1, $2) }
            let sc = Self.sample(ks, time(b.scale.globalSequence), interpolation: b.scale.interpolation) { simd_mix($0, $1, SIMD3(repeating: $2)) }
            var m = Self.translation(b.pivot)
            if let tr { m *= Self.translation(tr) }
            if let rot { m *= simd_float4x4(rot) }
            if let sc { m *= simd_float4x4(diagonal: SIMD4(sc, 1)) }
            m *= Self.translation(-b.pivot)
            mats[i] = (b.parent >= 0 && b.parent < i) ? mats[b.parent] * m : m
        }
        return mats
    }

    private static func translation(_ v: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(v, 1)
        return m
    }

    /// Skinned positions and normals in scene space (X right, Y up, Z toward camera).
    func skin(_ mats: [simd_float4x4]) -> (positions: [SIMD3<Float>], normals: [SIMD3<Float>]) {
        let n = bindPositions.count
        var pos = [SIMD3<Float>](repeating: .zero, count: n)
        var nor = [SIMD3<Float>](repeating: .zero, count: n)
        let count = mats.count
        for i in 0..<n {
            let p = SIMD4(bindPositions[i], 1), q = SIMD4(bindNormals[i], 0)
            let w = weights[i], b = boneIndices[i]
            var accP = SIMD4<Float>(repeating: 0), accN = SIMD4<Float>(repeating: 0)
            var total: Float = 0
            for k in 0..<4 where w[k] > 0 {
                let bi = Int(b[k])
                let m = bi < count ? mats[bi] : matrix_identity_float4x4
                accP += w[k] * (m * p); accN += w[k] * (m * q)
                total += w[k]
            }
            if total == 0 { accP = p; accN = q } else if total < 0.999 { accP /= total }
            pos[i] = SIMD3(accP.y, accP.z, accP.x)
            let nn = SIMD3(accN.y, accN.z, accN.x)
            nor[i] = simd_length(nn) > 0 ? simd_normalize(nn) : nn
        }
        return (pos, nor)
    }
}

/// AnimationData.dbc names, loaded once.
final class AnimationNames: @unchecked Sendable {
    static let shared = AnimationNames()
    private var cache: [Int: String]?
    private let lock = NSLock()
    func names(_ read: (String) -> Data?) -> [Int: String] {
        lock.lock(); defer { lock.unlock() }
        if let c = cache { return c }
        var out: [Int: String] = [:]
        if let d = read("DBFilesClient\\AnimationData.dbc"), let f = try? DBCFile(data: d) {
            for r in 0..<f.recordCount { out[Int(f.uint(r, 0))] = f.string(r, 1) }
        }
        cache = out
        return out
    }
}
