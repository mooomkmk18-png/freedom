// Freedom v0.3: textures and standing 3D characters from your own game files. No engine yet.
// ZIP/TEX/PRM layout follows the MIT-licensed decoders in github.com/kaustubhxd/ReFreedomFighters.
import SwiftUI
import SceneKit

@main
struct FFLauncherApp: App {
    var body: some Scene {
        WindowGroup { LauncherView() }
    }
}

struct Level: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

// level == nil means start the game normally, from the beginning.
struct Run: Identifiable {
    let id = UUID()
    let level: Level?
}

func documentsFolder() -> URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
}

func findLevels() -> [Level] {
    // The note makes the app's folder show up in the Files app.
    let note = documentsFolder().appendingPathComponent("PUT GAME FILES HERE.txt")
    try? "Copy your game's Scenes folder into this folder."
        .write(to: note, atomically: true, encoding: .utf8)

    guard let files = FileManager.default.enumerator(at: documentsFolder(), includingPropertiesForKeys: nil) else { return [] }
    var levels: [Level] = []
    for case let url as URL in files {
        if url.pathExtension.lowercased() == "zip",
           url.path.lowercased().contains("/scenes/"),
           !["loader", "errormessages"].contains(url.deletingPathExtension().lastPathComponent.lowercased()) {
            levels.append(Level(url: url))
        }
    }
    return levels.sorted { $0.name < $1.name }
}

struct LauncherView: View {
    @State private var levels: [Level] = []
    @State private var selected: Level?
    @State private var running: Run?
    @AppStorage("args") private var args = ""
    @AppStorage("showFPS") private var showFPS = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Play Game") { running = Run(level: nil) }
                        .disabled(levels.isEmpty)
                }
                Section("Custom launch") {
                    if levels.isEmpty {
                        Text("No levels yet. Copy your Scenes folder into Freedom using the Files app, then tap Rescan.")
                    } else {
                        Picker("Level", selection: $selected) {
                            ForEach(levels) { Text($0.name).tag(Optional($0)) }
                        }
                        .pickerStyle(.navigationLink)
                    }
                    Button("Rescan", action: rescan)
                }
                Section("Settings") {
                    Toggle("Show FPS", isOn: $showFPS)
                    TextField("Launch args, e.g. -noaudio", text: $args)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Button("Launch Level") { running = selected.map { Run(level: $0) } }
                        .disabled(selected == nil)
                }
            }
            .navigationTitle("Freedom")
            .onAppear(perform: rescan)
            .sheet(item: $running) { run in
                // A normal start opens the first mission.
                if let level = run.level ?? levels.first(where: { $0.name.uppercased().hasPrefix("FF-C01A") }) ?? levels.first {
                    TextureView(level: level) { running = nil }
                }
            }
        }
    }

    private func rescan() {
        levels = findLevels()
        if selected == nil || !levels.contains(where: { $0 == selected }) {
            selected = levels.first
        }
    }
}

// MARK: - Game file reading

struct GameError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension Array where Element == UInt8 {
    func number(_ offset: Int, _ count: Int) throws -> Int {
        guard offset >= 0, offset + count <= self.count else { throw GameError("File is cut off or not the expected format.") }
        var value = 0
        for i in 0..<count { value |= Int(self[offset + i]) << (8 * i) }
        return value
    }
    func u16(_ offset: Int) throws -> Int { try number(offset, 2) }
    func u32(_ offset: Int) throws -> Int { try number(offset, 4) }
    func bytes(_ offset: Int, _ length: Int) throws -> [UInt8] {
        guard offset >= 0, length >= 0, offset + length <= count else { throw GameError("File is cut off.") }
        return Array(self[offset..<(offset + length)])
    }
}

// Returns the first file inside the ZIP whose name ends with the suffix.
func unzip(_ url: URL, suffix: String) throws -> [UInt8] {
    let zip = [UInt8](try Data(contentsOf: url))
    var end = zip.count - 22
    while end >= 0, try zip.u32(end) != 0x06054b50 { end -= 1 }
    guard end >= 0 else { throw GameError("Not a ZIP file.") }
    var entry = try zip.u32(end + 16)
    for _ in 0..<(try zip.u16(end + 10)) {
        let method = try zip.u16(entry + 10)
        let packed = try zip.u32(entry + 20)
        let nameLength = try zip.u16(entry + 28)
        let local = try zip.u32(entry + 42)
        let name = String(decoding: try zip.bytes(entry + 46, nameLength), as: UTF8.self)
        if name.lowercased().hasSuffix(suffix) {
            let localName = try zip.u16(local + 26)
            let localExtra = try zip.u16(local + 28)
            let start = local + 30 + localName + localExtra
            let body = try zip.bytes(start, packed)
            if method == 0 { return body }
            guard method == 8 else { throw GameError("Unsupported ZIP compression.") }
            // Apple's .zlib means raw DEFLATE, which is what ZIP uses.
            let plain = try (Data(body) as NSData).decompressed(using: .zlib)
            return [UInt8](plain as Data)
        }
        let extra = try zip.u16(entry + 30)
        let comment = try zip.u16(entry + 32)
        entry += 46 + nameLength + extra + comment
    }
    throw GameError("No \(suffix) file in this level.")
}

struct Texture: Identifiable, Hashable {
    let id: Int
    let offset: Int
    let name: String
}

// The TEX file starts with a pointer to a table of 2048 record offsets.
func listTextures(_ tex: [UInt8]) throws -> [Texture] {
    let table = try tex.u32(0)
    var result: [Texture] = []
    for slot in 0..<2048 {
        let offset = try tex.u32(table + 4 * slot)
        if offset == 0 { continue }
        var end = offset + 36
        while end < tex.count, tex[end] != 0 { end += 1 }
        let name = String(decoding: try tex.bytes(offset + 36, end - offset - 36), as: UTF8.self)
        result.append(Texture(id: slot, offset: offset, name: name))
    }
    return result.sorted { $0.name < $1.name }
}

func decodeTexture(_ tex: [UInt8], _ texture: Texture) throws -> CGImage {
    let o = texture.offset
    let type = String(decoding: try tex.bytes(o + 4, 4), as: UTF8.self)
    let height = try tex.u16(o + 16)
    let width = try tex.u16(o + 18)
    let mipCount = try tex.u32(o + 20)
    guard width > 0, height > 0, width <= 4096, height <= 4096 else { throw GameError("Bad texture size.") }

    var p = o + 36 + texture.name.utf8.count + 1
    let size = try tex.u32(p)
    let source = try tex.bytes(p + 4, size)
    var rgba = [UInt8](repeating: 255, count: width * height * 4)

    switch type {
    case "ABGR":
        guard source.count >= rgba.count else { throw GameError("Texture data is too short.") }
        rgba = Array(source[0..<rgba.count])
    case "1TXD", "3TXD":
        try decodeDXT(source, width, height, dxt3: type == "3TXD", into: &rgba)
    case "NLAP", "OLAP":
        for _ in 0..<mipCount {
            let mipSize = try tex.u32(p)
            p += 4 + mipSize
        }
        let colorCount = try tex.u32(p)
        let palette = try tex.bytes(p + 4, 4 * colorCount)
        guard source.count >= width * height else { throw GameError("Texture data is too short.") }
        for i in 0..<(width * height) {
            let c = Int(source[i]) * 4
            guard c + 3 < palette.count else { throw GameError("Bad palette index.") }
            for k in 0..<3 { rgba[i * 4 + k] = palette[c + k] }
        }
    default:
        throw GameError("Unknown texture type \(type).")
    }

    guard let provider = CGDataProvider(data: Data(rgba) as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { throw GameError("Could not make the image.") }
    return image
}

func decodeDXT(_ source: [UInt8], _ width: Int, _ height: Int, dxt3: Bool, into out: inout [UInt8]) throws {
    func color(_ c: Int) -> [Int] {
        let r = (c >> 11) & 31, g = (c >> 5) & 63, b = c & 31
        return [(r << 3) | (r >> 2), (g << 2) | (g >> 4), (b << 3) | (b >> 2)]
    }
    var o = 0
    for blockY in 0..<((height + 3) / 4) {
        for blockX in 0..<((width + 3) / 4) {
            if dxt3 { o += 8 }  // skip alpha, the preview is opaque
            let c0 = try source.u16(o), c1 = try source.u16(o + 2)
            let bits = try source.u32(o + 4)
            o += 8
            let a = color(c0), b = color(c1)
            var palette = [a, b, [0, 0, 0], [0, 0, 0]]
            for k in 0..<3 {
                if c0 > c1 || dxt3 {
                    palette[2][k] = (2 * a[k] + b[k]) / 3
                    palette[3][k] = (a[k] + 2 * b[k]) / 3
                } else {
                    palette[2][k] = (a[k] + b[k]) / 2
                }
            }
            for py in 0..<4 {
                for px in 0..<4 {
                    let x = blockX * 4 + px, y = blockY * 4 + py
                    if x >= width || y >= height { continue }
                    let chosen = palette[(bits >> (2 * (py * 4 + px))) & 3]
                    let q = (y * width + x) * 4
                    for k in 0..<3 { out[q + k] = UInt8(chosen[k]) }
                }
            }
        }
    }
}

// MARK: - Texture screen

struct TextureView: View {
    let level: Level
    let close: () -> Void

    @State private var tex: [UInt8] = []
    @State private var textures: [Texture] = []
    @State private var selected: Texture?
    @State private var message = "Loading..."
    @State private var model: CharacterModel?
    @State private var note = ""

    var body: some View {
        VStack(spacing: 12) {
            Text(level.name).font(.headline)
            if let selected = selected {
                preview(selected)
                Picker("Texture", selection: $selected) {
                    ForEach(textures) { Text($0.name).tag(Optional($0)) }
                }
                .pickerStyle(.wheel)
                Button("Show 3D Model") { showModel(selected) }
                    .buttonStyle(.borderedProminent)
                if !note.isEmpty { Text(note).font(.footnote) }
            } else {
                Text(message)
            }
            Button("Back", action: close)
        }
        .padding()
        .task { load() }
        .onChange(of: selected) { _ in note = "" }
        .sheet(item: $model) { shown in
            VStack {
                SceneView(scene: shown.scene, pointOfView: shown.camera, options: [.allowsCameraControl])
                Text("Drag to spin, pinch to zoom")
                Button("Back") { model = nil }
            }
            .padding(.bottom)
        }
    }

    private func showModel(_ texture: Texture) {
        do {
            let prm = try unzip(level.url, suffix: ".prm")
            model = try buildModel(prm, texture: texture.id, image: try decodeTexture(tex, texture))
            if model == nil { note = "No character uses this texture. Try a Hero or FreedomFighter one." }
        } catch {
            note = error.localizedDescription
        }
    }

    @ViewBuilder
    private func preview(_ texture: Texture) -> some View {
        switch Result(catching: { try decodeTexture(tex, texture) }) {
        case .success(let image):
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 320)
        case .failure(let error):
            Text(error.localizedDescription)
        }
    }

    private func load() {
        do {
            tex = try unzip(level.url, suffix: ".tex")
            textures = try listTextures(tex)
            selected = textures.first { $0.name.contains("Hero") } ?? textures.first
            if textures.isEmpty { message = "No textures in this level." }
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: - Character models

struct CharacterModel: Identifiable {
    let id = UUID()
    let scene: SCNScene
    let camera: SCNNode
}

extension Array where Element == UInt8 {
    func float(_ offset: Int) throws -> Float {
        Float(bitPattern: UInt32(try u32(offset)))
    }
}

// Character parts are PRM entries that start with the type word 0x00010100.
func skinnedEntries(_ prm: [UInt8]) throws -> [Int] {
    var found: [Int] = []
    var i = 0
    while i + 0xa0 <= prm.count {
        if prm[i] == 0, prm[i + 1] == 1, prm[i + 2] == 1, prm[i + 3] == 0 {
            let bones = try prm.u32(i + 0x7c)
            let remap = try prm.u32(i + 0x98)
            let extra = try prm.u32(i + 0x88)
            let vertexCount = try prm.u16(i + 0x0e)
            let vertexStart = try prm.u32(i + 0x14)
            let indexStart = try prm.u32(i + 0x3c)
            let indexWords = try prm.u32(i + 0x40)
            if bones > 0, bones <= 128, remap < 64, extra < prm.count, vertexCount > 0,
               vertexStart + 52 * vertexCount <= prm.count, indexStart + 2 * indexWords <= prm.count {
                found.append(i)
            }
        }
        i += 1
    }
    return found
}

// One part: positions and UVs (52 bytes per vertex) plus triangle strips.
func partGeometry(_ prm: [UInt8], _ entry: Int) throws -> (SCNGeometry, [SCNVector3]) {
    let vertexCount = try prm.u16(entry + 0x0e)
    let vertexStart = try prm.u32(entry + 0x14)
    var points: [SCNVector3] = []
    var uvs: [CGPoint] = []
    for i in 0..<vertexCount {
        let o = vertexStart + 52 * i
        let x = try prm.float(o)
        let y = try prm.float(o + 4)
        let z = try prm.float(o + 8)
        points.append(SCNVector3(x, y, -z))  // the game's Z points the other way
        let u = try prm.float(o + 44)
        let v = try prm.float(o + 48)
        uvs.append(CGPoint(x: CGFloat(u), y: CGFloat(v)))
    }

    var cursor = try prm.u32(entry + 0x3c)
    let strips = try prm.u16(cursor)
    cursor += 2
    var indices: [UInt16] = []
    for _ in 0..<strips {
        let length = try prm.u16(cursor)
        cursor += 2
        var strip: [Int] = []
        for _ in 0..<length {
            let index = try prm.u16(cursor)
            guard index < vertexCount else { throw GameError("Bad triangle data.") }
            strip.append(index)
            cursor += 2
        }
        for j in 0..<max(0, length - 2) {
            let a = strip[j], b = strip[j + 1], c = strip[j + 2]
            if a == b || b == c || a == c { continue }
            let triangle = j % 2 == 1 ? [b, a, c] : [a, b, c]
            indices.append(contentsOf: triangle.map { UInt16($0) })
        }
    }

    let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: points), SCNGeometrySource(textureCoordinates: uvs)],
                               elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
    return (geometry, points)
}

func buildModel(_ prm: [UInt8], texture: Int, image: CGImage) throws -> CharacterModel? {
    let entries = try skinnedEntries(prm)
    let known = Set(entries)
    var linked = Set<Int>()
    for entry in entries { linked.insert(try prm.u32(entry + 0x08)) }

    // Each model is a chain of parts linked through offset 0x08.
    var best: [Int] = []
    var bestSize = 0
    for head in entries where !linked.contains(head) {
        var chain: [Int] = []
        var entry = head
        while known.contains(entry), !chain.contains(entry) {
            chain.append(entry)
            entry = try prm.u32(entry + 0x08)
        }
        var uses = false
        var size = 0
        for part in chain {
            if try prm.u32(part + 0x04) & 0x7ff == texture { uses = true }
            size += try prm.u16(part + 0x0e)
        }
        if uses, size > bestSize {
            best = chain
            bestSize = size
        }
    }
    if best.isEmpty { return nil }

    let material = SCNMaterial()
    material.diffuse.contents = image
    material.lightingModel = .constant
    material.isDoubleSided = true

    let body = SCNNode()
    var all: [SCNVector3] = []
    for entry in best {
        let materialID = try prm.u32(entry + 0x04) & 0x7ff
        if materialID != texture { continue }
        let (geometry, points) = try partGeometry(prm, entry)
        geometry.materials = [material]
        body.addChildNode(SCNNode(geometry: geometry))
        all += points
    }

    let xs = all.map { $0.x }, ys = all.map { $0.y }, zs = all.map { $0.z }
    let height = (ys.max() ?? 0) - (ys.min() ?? 0)
    body.position = SCNVector3(-((xs.min() ?? 0) + (xs.max() ?? 0)) / 2,
                               -((ys.min() ?? 0) + (ys.max() ?? 0)) / 2,
                               -((zs.min() ?? 0) + (zs.max() ?? 0)) / 2)

    let camera = SCNNode()
    camera.camera = SCNCamera()
    camera.camera?.zFar = Double(height) * 20
    camera.position = SCNVector3(0, 0, height * 2)

    let scene = SCNScene()
    scene.background.contents = UIColor(white: 0.12, alpha: 1)
    scene.rootNode.addChildNode(body)
    scene.rootNode.addChildNode(camera)
    return CharacterModel(scene: scene, camera: camera)
}
