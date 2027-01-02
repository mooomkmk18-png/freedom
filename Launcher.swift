// Freedom v0.32: walk around levels, view textures and animated characters, all from your own game files.
// ZIP/TEX/PRM/ANM layout and skinning math follows the MIT-licensed decoders in github.com/kaustubhxd/ReFreedomFighters.
import SwiftUI
import SceneKit
import Metal
import AVFoundation
import GameController
import simd

// Which ways the screen may turn right now. Only the main menu is sideways only.
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var allowed: UIInterfaceOrientationMask = .allButUpsideDown

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppDelegate.allowed
    }
}

func turnScreen(_ mask: UIInterfaceOrientationMask) {
    AppDelegate.allowed = mask
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
        var shown = scene.windows.first?.rootViewController
        while let screen = shown {
            screen.setNeedsUpdateOfSupportedInterfaceOrientations()
            shown = screen.presentedViewController
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
    }
}

@main
struct FFLauncherApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup { LauncherView() }
    }
}

struct Level: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var isMenu: Bool { name.lowercased() == "ff-startup" }
    var title: String { isMenu ? "Main Menu (\(name))" : name }
}

// level == nil means start the game normally, from the beginning.
struct Run: Identifiable {
    let id = UUID()
    let level: Level?
    var difficulty = 2  // 0 to 3, as picked for the profile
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
    @State private var viewing: Level?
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
                            ForEach(levels) { Text($0.title).tag(Optional($0)) }
                        }
                        .pickerStyle(.navigationLink)
                    }
                    Button("Textures and characters") { viewing = selected }
                        .disabled(selected == nil)
                    Button("Rescan", action: rescan)
                }
                Section("Settings") {
                    Toggle("Show FPS", isOn: $showFPS)
                    TextField("Launch args, e.g. -flyspeed 900", text: $args)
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
            .sheet(item: $viewing) { level in
                TextureView(level: level) { viewing = nil }
            }
            .fullScreenCover(item: $running, onDismiss: { turnScreen(.allButUpsideDown) }) { run in
                // Play Game opens the main menu, or the first mission if there are no menu files.
                let fallback = levels.first(where: { $0.name.uppercased().hasPrefix("FF-C01A") }) ?? levels.first
                if let level = run.level ?? levels.first(where: { $0.isMenu }) ?? fallback {
                    if level.isMenu {
                        MenuHost(level: level) { running = nil }
                    } else {
                        WorldView(level: level) { running = nil }
                    }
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

// MARK: - Main menu

// The menu is drawn from the game's own FF-StartUp files, laid out like the PC game
// on its 640 x 360 screen.
struct MenuArt {
    let level: Level
    let backdrop: UIImage
    let credits: String
}

func loadMenuArt(_ level: Level) throws -> MenuArt {
    let tex = try unzip(level.url, suffix: ".tex")
    let textures = try listTextures(tex)
    func picture(_ name: String, alpha: Bool) throws -> UIImage {
        guard let found = textures.first(where: { $0.name == name }) else { throw GameError("The menu picture \(name) is missing.") }
        return UIImage(cgImage: try decodeTexture(tex, found, keepAlpha: alpha))
    }
    // The street is stored in pieces. These are their places in a 640 wide picture.
    let places: [(number: Int, x: Int, y: Int)] = [
        (0, 0, 0), (1, 256, 0), (2, 512, 0), (3, 512, 128),
        (179, 0, 256), (180, 128, 256), (181, 256, 256), (182, 384, 256), (183, 512, 256)]
    var pieces: [(image: UIImage, x: Int, y: Int)] = []
    for place in places {
        pieces.append((try picture("FFstartmenu02_b#\(place.number)", alpha: false), place.x, place.y))
    }
    let top = try picture("FFscanlines_top#0", alpha: true)
    let bottom = try picture("FFscanlines_bottom#0", alpha: true)

    let format = UIGraphicsImageRendererFormat()
    format.scale = 3
    format.opaque = true
    let size = CGSize(width: 640, height: 360)
    let backdrop = UIGraphicsImageRenderer(size: size, format: format).image { context in
        UIColor.black.setFill()
        context.fill(CGRect(origin: .zero, size: size))
        for piece in pieces {
            piece.image.draw(in: CGRect(x: CGFloat(piece.x), y: CGFloat(piece.y - 36),
                                        width: piece.image.size.width, height: piece.image.size.height))
        }
        // The striped shades that fade the picture out above and below.
        top.draw(in: CGRect(x: 0, y: 82, width: 640, height: 64))
        bottom.draw(in: CGRect(x: 0, y: 133, width: 640, height: 64))
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 83))
        context.fill(CGRect(x: 0, y: 196, width: 640, height: 164))
    }

    // The names for the credits are in the text file.
    var credits = ""
    if let loc = try? unzip(level.url, suffix: ".loc"),
       let mark = Data(loc).range(of: Data("CreditList\u{0}\u{1}All\u{0}\u{1}".utf8)) {
        let rest = loc[mark.upperBound...].prefix(while: { $0 != 0 })
        credits = String(decoding: rest, as: UTF8.self)
    }
    return MenuArt(level: level, backdrop: backdrop, credits: credits)
}

// Reads the menu's pictures, then shows it.
struct MenuHost: View {
    let level: Level
    let close: () -> Void
    @State private var art: MenuArt?
    @State private var problem: String?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let art = art {
                MainMenuView(art: art, close: close)
            } else {
                VStack(alignment: .leading) {
                    Button("Back", action: close).buttonStyle(.borderedProminent)
                    Text(problem ?? "Loading menu...").foregroundColor(.white)
                }
                .padding()
            }
        }
        .onAppear { turnScreen(.landscape) }
        .task {
            let level = self.level
            let built = await Task.detached(priority: .userInitiated) {
                Result { try loadMenuArt(level) }
            }.value
            switch built {
            case .success(let ready): art = ready
            case .failure(let error): problem = error.localizedDescription
            }
        }
    }
}

// One player's own saved data.
struct Profile: Codable, Identifiable {
    var id = UUID()
    var name: String
    var difficulty: Int
    var unlocked = 1  // highest chapter reached, 1 to 9
}

func loadProfiles() -> [Profile] {
    guard let data = UserDefaults.standard.data(forKey: "profiles"),
          let list = try? JSONDecoder().decode([Profile].self, from: data) else { return [] }
    return list
}

func saveProfiles(_ list: [Profile]) {
    if let data = try? JSONEncoder().encode(list) {
        UserDefaults.standard.set(data, forKey: "profiles")
    }
}

// PC saves come as files named 1.1, 1.2 and 1.3. The .1.1 one is packed with DEFLATE
// after 21 bytes and names the level the player is on.
func findPCSaves() -> [String] {
    guard let files = FileManager.default.enumerator(at: documentsFolder(), includingPropertiesForKeys: nil) else { return [] }
    var names: [String] = []
    for case let url as URL in files {
        let file = url.lastPathComponent
        guard file == "1.1" || file.hasSuffix(".1.1"),
              let data = try? Data(contentsOf: url), data.count > 21,
              let plain = try? (data.subdata(in: 21..<data.count) as NSData).decompressed(using: .zlib),
              (plain as Data).range(of: Data("SinglePlayer".utf8)) != nil else { continue }
        // The profile is named after the file, or after its folder when the file is just "1.1".
        var name = file == "1.1" ? url.deletingLastPathComponent().lastPathComponent : String(file.dropLast(4))
        if ["documents", "saves"].contains(name.lowercased()) { name = "PC Save" }
        names.append(name)
    }
    return names
}

enum MenuScreen: Equatable {
    case main, single, difficulty, name, load, locations, delete
    case options, keyboard, mouse, sound, graphic, autosave
    case quit, credits

    var title: String {
        switch self {
        case .main: return "GAME MENU"
        case .single: return "SINGLE PLAYER"
        case .difficulty: return "CHOOSE DIFFICULTY LEVEL"
        case .name: return "ENTER PROFILE NAME"
        case .load: return "LOAD GAME"
        case .locations: return "LOCATIONS"
        case .delete: return "DELETE PROFILE"
        case .options: return "OPTIONS"
        case .keyboard: return "KEYBOARD"
        case .mouse: return "MOUSE"
        case .sound: return "SOUND"
        case .graphic: return "GRAPHIC"
        case .autosave: return "AUTOSAVE"
        case .quit: return "QUIT GAME"
        case .credits: return ""
        }
    }

    var back: MenuScreen? {
        switch self {
        case .main: return nil
        case .single, .options, .quit, .credits: return .main
        case .difficulty, .load, .delete: return .single
        case .locations: return .load
        case .name: return .difficulty
        case .keyboard, .mouse, .sound, .graphic, .autosave: return .options
        }
    }
}

// Grey text that turns white under your finger, like the PC menu under the mouse.
struct MenuWord: ButtonStyle {
    var bright = false
    var tint = Color(white: 0.56)
    let touched: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundColor(configuration.isPressed || bright ? .white : tint)
            .contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { pressed in
                if pressed { touched() }
            }
    }
}

struct MainMenuView: View {
    let art: MenuArt
    let close: () -> Void
    @State private var screen = MenuScreen.main
    @State private var running: Run?
    @State private var profiles: [Profile] = []
    @State private var chosen = 0
    @State private var newName = ""
    @State private var newDifficulty = 2
    @State private var sounds: Sounds?
    @State private var missing: String?
    @State private var creditsStart = Date()
    @AppStorage("effects") private var effects = 1.0
    @AppStorage("showFPS") private var showFPS = true

    private let difficulties = [
        "DEMONSTRATOR: A WALK IN THE PARK", "REBEL: HAVE A BLAST",
        "FREEDOM FIGHTER: YOU GOT WHAT IT TAKES?", "REVOLUTIONARY: AGAINST ALL ODDS"]
    // The place names and their chapter numbers, from the game's text file.
    private let places: [(name: String, chapter: Int)] = [
        ("SOVIET DOMINATION", 2), ("IN A NEW YORK MINUTE", 3), ("BREAKING FREE!", 4),
        ("DESPERATE REVENGE", 5), ("ENEMY WITHIN", 6), ("WINTER REVOLT", 7),
        ("ON THIN ICE", 8), ("LIBERTY ISLAND", 9)]

    var body: some View {
        GeometryReader { space in
            let s: CGFloat = space.size.width / 640
            let middle: CGFloat = space.size.height / 2
            ZStack(alignment: .topLeading) {
                Color.black
                Image(uiImage: art.backdrop)
                    .resizable()
                    .frame(width: 640 * s, height: 360 * s)
                    .offset(y: middle - 180 * s)
                if screen == .credits { creditRoll(s, middle) }
                ZStack(alignment: .topLeading) {
                    Color.clear
                    words(s, middle)
                }
                .id(screen)
                .transition(.opacity)
            }
            .frame(width: space.size.width, height: space.size.height, alignment: .topLeading)
            .clipped()
        }
        .ignoresSafeArea()
        .statusBarHidden()
        .onAppear {
            if sounds == nil { sounds = Sounds(level: art.level.url) }
            profiles = loadProfiles()
        }
        .fullScreenCover(item: $running) { run in
            if let level = run.level {
                WorldView(level: level, difficulty: run.difficulty) {
                    running = nil
                    screen = .main
                }
            }
        }
    }

    private func tick() { sounds?.play("Scroll_Item", 0.8) }

    private func go(_ next: MenuScreen) {
        sounds?.play("Select_Item", 0.9)
        missing = nil
        if next == .credits { creditsStart = Date() }
        withAnimation(.easeInOut(duration: 0.25)) { screen = next }
    }

    // Puts something at a spot on the PC game's 640 x 360 screen.
    private func at<Content: View>(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat, _ middle: CGFloat,
                                   @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .fixedSize()
            .frame(height: 30, alignment: .leading)
            .offset(x: x * s, y: middle + (y - 180) * s - 15)
    }

    private func word(_ text: String, _ s: CGFloat, bright: Bool = false, size: CGFloat = 9.5,
                      tint: Color = Color(white: 0.56), action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.custom("Helvetica-Bold", size: size * s))
                .frame(height: max(15 * s, 19))
        }
        .buttonStyle(MenuWord(bright: bright, tint: tint, touched: tick))
    }

    private func plain(_ text: String, _ s: CGFloat, white: Double = 0.56) -> some View {
        Text(text)
            .font(.custom("Helvetica-Bold", size: 9.5 * s))
            .foregroundColor(Color(white: white))
    }

    private func line(_ y: CGFloat, _ s: CGFloat, _ middle: CGFloat) -> some View {
        Rectangle()
            .fill(Color(white: 0.4))
            .frame(width: 270 * s, height: 1)
            .offset(x: 217 * s, y: middle + (y - 180) * s)
    }

    @ViewBuilder
    private func words(_ s: CGFloat, _ middle: CGFloat) -> some View {
        // The name screen sits higher so the keyboard does not cover it.
        at(217, screen == .name ? 92 : 148, s, middle) {
            Text(screen.title)
                .font(.system(size: 16 * s, weight: .black))
                .italic()
                .foregroundColor(.white)
        }
        content(s, middle)
        if let back = screen.back {
            at(217, screen == .locations ? 294 : (screen == .name ? 154 : 272), s, middle) {
                word("BACK", s, size: 8.5) { go(back) }
            }
        }
        if let note = missing {
            at(217, 312, s, middle) { plain(note, s, white: 0.7) }
        }
    }

    @ViewBuilder
    private func content(_ s: CGFloat, _ middle: CGFloat) -> some View {
        switch screen {
        case .main:
            at(217, 167, s, middle) {
                HStack(spacing: 7 * s) {
                    word("SINGLE PLAYER", s, bright: true) { go(.single) }
                    word("OPTIONS", s) { go(.options) }
                    word("QUIT GAME", s) { go(.quit) }
                    word("CREDITS", s) { go(.credits) }
                }
            }
        case .single:
            at(217, 167, s, middle) {
                HStack(spacing: 7 * s) {
                    word("NEW", s) { go(.difficulty) }
                    word("LOAD", s) { go(.load) }
                    word("DELETE PROFILE", s) { go(.delete) }
                }
            }
        case .difficulty:
            ForEach(difficulties.indices, id: \.self) { i in
                at(217, 168 + CGFloat(i) * 17, s, middle) {
                    word(difficulties[i], s) {
                        newDifficulty = i
                        newName = ""
                        go(.name)
                    }
                }
            }
        case .name:
            at(217, 112, s, middle) {
                TextField("Player", text: $newName)
                    .font(.custom("Helvetica-Bold", size: 11 * s))
                    .foregroundColor(.white)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(create)
                    .frame(width: 200 * s)
            }
            line(121, s, middle)
            at(217, 134, s, middle) {
                word("CREATE PROFILE", s, bright: true, action: create)
            }
        case .load:
            profileCard(s, middle)
            if let profile = current {
                at(217, 238, s, middle) {
                    word("START GAME", s) {
                        // A new profile has no places to pick yet: it starts at the beginning.
                        if profile.unlocked > 1 { go(.locations) } else { start(chapter: 1) }
                    }
                }
            }
            at(217, 255, s, middle) {
                word("IMPORT PC SAVE", s, action: importSaves)
            }
        case .delete:
            profileCard(s, middle)
            if current != nil {
                at(217, 240, s, middle) {
                    word("DELETE PROFILE", s, tint: Color(red: 0.85, green: 0.55, blue: 0.1)) {
                        profiles.remove(at: min(chosen, profiles.count - 1))
                        chosen = 0
                        saveProfiles(profiles)
                        go(.single)
                    }
                }
            }
        case .locations:
            let available = places.filter { $0.chapter <= (current?.unlocked ?? 1) }
            ForEach(available.indices, id: \.self) { i in
                at(217, 165 + CGFloat(i) * 15, s, middle) {
                    word(available[i].name, s) { start(chapter: available[i].chapter) }
                }
            }
        case .options:
            at(217, 167, s, middle) {
                HStack(spacing: 7 * s) {
                    word("KEYBOARD", s) { go(.keyboard) }
                    word("MOUSE", s) { go(.mouse) }
                    word("SOUND", s) { go(.sound) }
                    word("GRAPHIC", s) { go(.graphic) }
                    word("AUTOSAVE", s) { go(.autosave) }
                }
            }
        case .keyboard, .mouse:
            at(217, 170, s, middle) { plain("This port uses touch and controllers.", s) }
        case .sound:
            at(217, 172, s, middle) {
                HStack(spacing: 10 * s) {
                    plain("EFFECTS", s, white: 1)
                    Slider(value: $effects, in: 0...1)
                        .tint(.white)
                        .frame(width: 130 * s)
                    plain("\(Int((effects * 99).rounded()))", s, white: 1)
                }
            }
            at(217, 196, s, middle) { plain("MUSIC AND SPEECH ARE NOT IN YET", s) }
        case .graphic:
            at(217, 170, s, middle) {
                word(showFPS ? "SHOW FPS: ON" : "SHOW FPS: OFF", s, bright: true) { showFPS.toggle() }
            }
        case .autosave:
            at(217, 170, s, middle) { plain("AUTOSAVE: NOT IN YET", s) }
        case .quit:
            at(217, 167, s, middle) { plain("ARE YOU SURE?", s, white: 1) }
            at(217, 186, s, middle) {
                HStack(spacing: 10 * s) {
                    word("NO", s, bright: true) { go(.main) }
                    word("YES", s, action: close)
                }
            }
        case .credits:
            EmptyView()
        }
    }

    private var current: Profile? {
        profiles.indices.contains(chosen) ? profiles[chosen] : profiles.first
    }

    // The saved game as the PC menu shows it.
    @ViewBuilder
    private func profileCard(_ s: CGFloat, _ middle: CGFloat) -> some View {
        if let profile = current {
            at(217, 168, s, middle) { plain(profile.name, s) }
            at(390, 168, s, middle) {
                plain("Save game \(min(chosen, profiles.count - 1) + 1) of \(profiles.count)", s, white: 1)
            }
            if profiles.count > 1 {
                at(190, 168, s, middle) {
                    word("<", s, bright: true, size: 13) { chosen = (chosen + profiles.count - 1) % profiles.count }
                }
                at(496, 168, s, middle) {
                    word(">", s, bright: true, size: 13) { chosen = (chosen + 1) % profiles.count }
                }
            }
            line(177, s, middle)
            at(217, 188, s, middle) { plain(progress(profile.unlocked), s) }
            at(217, 206, s, middle) {
                HStack(spacing: 4 * s) {
                    plain("DIFFICULTY SETTINGS:", s)
                    plain(difficulties[max(0, min(3, profile.difficulty))], s, white: 1)
                }
            }
            line(215, s, middle)
        } else {
            at(217, 170, s, middle) { plain("No profiles found.", s) }
        }
    }

    private func progress(_ unlocked: Int) -> String {
        if unlocked >= 9 { return "ALL LOCATIONS UNLOCKED" }
        if unlocked <= 1 { return "NEW GAME" }
        return "LOCATIONS UNLOCKED: \(unlocked - 1) OF 8"
    }

    private func create() {
        let typed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        profiles.append(Profile(name: typed.isEmpty ? "Player" : typed, difficulty: newDifficulty))
        chosen = profiles.count - 1
        saveProfiles(profiles)
        go(.load)
    }

    private func importSaves() {
        let found = findPCSaves()
        for name in found where !profiles.contains(where: { $0.name == name }) {
            // The save does not tell which places are open, so an imported one opens them all.
            profiles.append(Profile(name: name, difficulty: 2, unlocked: 9))
            chosen = profiles.count - 1
        }
        saveProfiles(profiles)
        sounds?.play("Select_Item", 0.9)
        missing = found.isEmpty ? "Put your 1.1, 1.2 and 1.3 save files in Freedom/Saves first." : nil
    }

    private func creditRoll(_ s: CGFloat, _ middle: CGFloat) -> some View {
        TimelineView(.animation) { clock in
            let gone = CGFloat(clock.date.timeIntervalSince(creditsStart)) * 14 * s
            // Names come up from the bottom, lined up on their right edge.
            let lines = CGFloat(art.credits.split(separator: "\n", omittingEmptySubsequences: false).count)
            let tall: CGFloat = lines * 11 * s + 120 * s
            Text(art.credits)
                .font(.custom("Helvetica-Bold", size: 8.5 * s))
                .foregroundColor(Color(white: 0.6))
                .multilineTextAlignment(.trailing)
                .fixedSize()
                .frame(width: 220 * s, alignment: .trailing)
                .offset(y: 120 * s - gone.truncatingRemainder(dividingBy: tall))
                .frame(width: 220 * s, height: 110 * s, alignment: .top)
                .clipped()
                .mask(LinearGradient(colors: [.clear, .white, .white, .clear],
                                     startPoint: .top, endPoint: .bottom))
        }
        .offset(x: 260 * s, y: middle + 30 * s)
        .allowsHitTesting(false)
    }

    private func start(chapter: Int) {
        if let level = chapterLevel(chapter, in: findLevels()) {
            sounds?.play("Select_Item", 0.9)
            missing = nil
            running = Run(level: level, difficulty: current?.difficulty ?? 2)
        } else {
            missing = "Copy the FF-C0\(chapter) level files into Scenes first."
        }
    }

    private func chapterLevel(_ chapter: Int, in levels: [Level]) -> Level? {
        let mine = levels.filter {
            $0.name.uppercased().hasPrefix("FF-C0\(chapter)") && !$0.name.lowercased().contains("loader")
        }
        return mine.first(where: { $0.name.uppercased().hasSuffix("_MAIN") }) ?? mine.first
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

func decodeTexture(_ tex: [UInt8], _ texture: Texture, keepAlpha: Bool = false) throws -> CGImage {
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
        if !keepAlpha {
            for i in stride(from: 3, to: rgba.count, by: 4) { rgba[i] = 255 }
        }
    case "1TXD", "3TXD":
        try decodeDXT(source, width, height, dxt3: type == "3TXD", keepAlpha: keepAlpha, into: &rgba)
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
            for k in 0..<(keepAlpha ? 4 : 3) { rgba[i * 4 + k] = palette[c + k] }
        }
    default:
        throw GameError("Unknown texture type \(type).")
    }

    guard let provider = CGDataProvider(data: Data(rgba) as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: (keepAlpha ? CGImageAlphaInfo.last : CGImageAlphaInfo.noneSkipLast).rawValue),
                              provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { throw GameError("Could not make the image.") }
    return image
}

func decodeDXT(_ source: [UInt8], _ width: Int, _ height: Int, dxt3: Bool, keepAlpha: Bool,
               into out: inout [UInt8]) throws {
    func color(_ c: Int) -> [Int] {
        let r = (c >> 11) & 31, g = (c >> 5) & 63, b = c & 31
        return [(r << 3) | (r >> 2), (g << 2) | (g >> 4), (b << 3) | (b >> 2)]
    }
    var o = 0
    for blockY in 0..<((height + 3) / 4) {
        for blockX in 0..<((width + 3) / 4) {
            let alphaStart = o
            if dxt3 { o += 8 }  // 4 bits of alpha per pixel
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
                    if keepAlpha {
                        let pixel = py * 4 + px
                        if dxt3 {
                            let pair = try source.number(alphaStart + pixel / 2, 1)
                            let nibble = (pair >> (4 * (pixel % 2))) & 15
                            out[q + 3] = UInt8(nibble * 17)
                        } else if c0 <= c1, (bits >> (2 * pixel)) & 3 == 3 {
                            out[q + 3] = 0  // DXT1's see-through colour
                        }
                    }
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
            ModelView(model: shown) { model = nil }
        }
    }

    private func showModel(_ texture: Texture) {
        do {
            let prm = try unzip(level.url, suffix: ".prm")
            let image = try decodeTexture(tex, texture)
            let anm = try? unzip(level.url, suffix: ".anm")  // without it the model just stands
            model = try buildModel(prm, anm: anm, tex: tex, textures: textures, texture: texture.id, image: image)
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

// SwiftUI's SceneView can't show the FPS bar, so this wraps SceneKit's own view.
struct GameSceneView: UIViewRepresentable {
    let scene: SCNScene
    let camera: SCNNode
    let showFPS: Bool

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = scene
        view.pointOfView = camera
        view.allowsCameraControl = true
        view.rendersContinuously = true
        view.showsStatistics = showFPS
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        view.showsStatistics = showFPS
    }
}

// "-animspeed 0.5" in the launch args sets the starting animation speed.
func launchNumber(_ name: String, in args: String) -> Double? {
    let words = args.split(separator: " ").map(String.init)
    guard let i = words.firstIndex(of: name), i + 1 < words.count else { return nil }
    return Double(words[i + 1])
}

struct ModelView: View {
    let model: CharacterModel
    let close: () -> Void
    @State private var clip = -1
    @State private var speed = 1.0
    @AppStorage("showFPS") private var showFPS = true
    @AppStorage("args") private var args = ""

    var body: some View {
        VStack(spacing: 8) {
            GameSceneView(scene: model.scene, camera: model.camera, showFPS: showFPS)
            if model.clips.isEmpty {
                Text("No animations found for this character.")
            } else {
                Picker("Animation", selection: $clip) {
                    Text("Standing still").tag(-1)
                    ForEach(model.clips.indices, id: \.self) { Text(model.clips[$0].name).tag($0) }
                }
                .pickerStyle(.menu)
                if model.clips.indices.contains(clip) {
                    Text(model.clips[clip].timing).font(.footnote)
                }
                HStack {
                    Text(String(format: "Speed %.2fx", speed)).monospacedDigit()
                    Slider(value: $speed, in: 0.25...2, step: 0.25)
                }
                .padding(.horizontal)
            }
            if model.skipped > 0 {
                Text("\(model.skipped) body parts couldn't load.").font(.footnote)
            }
            Text("Drag to spin, pinch to zoom")
            Button("Back", action: close)
        }
        .padding(.bottom)
        .onAppear {
            speed = min(2, max(0.25, launchNumber("-animspeed", in: args) ?? 1))
            if !model.clips.isEmpty { clip = 0 }
        }
        .onChange(of: clip) { model.play($0, speed: speed) }
        .onChange(of: speed) { model.play(clip, speed: $0) }
    }
}

extension Array where Element == UInt8 {
    func float(_ offset: Int) throws -> Float {
        Float(bitPattern: UInt32(try u32(offset)))
    }
    func floats3(_ offset: Int) throws -> SIMD3<Float> {
        let x = try float(offset)
        let y = try float(offset + 4)
        let z = try float(offset + 8)
        return SIMD3<Float>(x, y, z)
    }
    func floats4(_ offset: Int) throws -> SIMD4<Float> {
        let first = try floats3(offset)
        let w = try float(offset + 12)
        return SIMD4<Float>(first.x, first.y, first.z, w)
    }
    func text(_ offset: Int, limit: Int) -> String {
        var end = offset
        while end >= 0, end < count, end < offset + limit, self[end] != 0 { end += 1 }
        guard offset >= 0, offset <= end else { return "" }
        return String(decoding: self[offset..<end], as: UTF8.self)
    }
}

struct Bone {
    let name: String
    let parent: Int
    let q: SIMD4<Float>
    let t: SIMD3<Float>
    let restR: simd_float3x3
    let restT: SIMD3<Float>
}

struct Part {
    let points: [SIMD3<Float>]
    let weights: [SIMD4<Float>]
    let bones: [SIMD4<Int32>]
    let uvs: SCNGeometrySource
    let triangles: SCNGeometryElement
    let material: SCNMaterial
    let node: SCNNode
}

func geometry(_ points: [SIMD3<Float>], _ uvs: SCNGeometrySource, _ triangles: SCNGeometryElement,
              _ material: SCNMaterial) -> SCNGeometry {
    // The game's Z points the other way.
    let vertices = points.map { SCNVector3($0.x, $0.y, -$0.z) }
    let result = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), uvs], elements: [triangles])
    result.materials = [material]
    return result
}

// MARK: Skeleton and skin

func skeleton(_ prm: [UInt8], _ entry: Int) throws -> (bones: [Bone], rows: [UInt8]) {
    let count = try prm.u32(entry + 0x7c)
    let locals = try prm.u32(entry + 0x84)
    let rests = try prm.u32(entry + 0x88)
    let names = try prm.u32(entry + 0x90)
    let map = try prm.u32(entry + 0x94)
    let flip = simd_float3x3(rows: [SIMD3<Float>(0, 0, 1), SIMD3<Float>(0, 1, 0), SIMD3<Float>(1, 0, 0)])
    var bones: [Bone] = []
    for i in 0..<count {
        let parentRaw = try prm.u32(names + 48 * i + 12)
        let parent = Int(Int32(bitPattern: UInt32(parentRaw)))
        guard parent < i else { throw GameError("Bad skeleton.") }
        let g = rests + 48 * i
        let row0 = try prm.floats3(g)
        let row1 = try prm.floats3(g + 12)
        let row2 = try prm.floats3(g + 24)
        let stored = simd_float3x3(rows: [row0, row1, row2])
        let q = try prm.floats4(locals + 28 * i)
        let t = try prm.floats3(locals + 28 * i + 16)
        let restT = try prm.floats3(g + 36)
        bones.append(Bone(name: prm.text(names + 48 * i + 28, limit: 16), parent: parent,
                          q: q, t: t, restR: stored.transpose * flip, restT: restT))
    }
    return (bones, try prm.bytes(map, 96))
}

// One part: 52 bytes per vertex (position, weights, bone picks, UV) plus triangle strips.
func readPart(_ prm: [UInt8], _ entry: Int, boneCount: Int, material: SCNMaterial) throws -> Part {
    var remap: [Int] = []
    let runs = try prm.u32(entry + 0x98)
    let table = try prm.u32(entry + 0x9c)
    for i in 0..<runs {
        let length = try prm.u32(table + 8 * i)
        let start = try prm.u32(table + 8 * i + 4)
        guard length <= 12 * boneCount, start <= 12 * boneCount else { throw GameError("Bad bone list.") }
        for bone in (start / 12)..<((start + length) / 12) { remap.append(bone) }
    }

    let vertexCount = try prm.u16(entry + 0x0e)
    let vertexStart = try prm.u32(entry + 0x14)
    var points: [SIMD3<Float>] = []
    var weights: [SIMD4<Float>] = []
    var picks: [SIMD4<Int32>] = []
    var uvs: [CGPoint] = []
    for i in 0..<vertexCount {
        let o = vertexStart + 52 * i
        points.append(try prm.floats3(o))
        let w = try prm.floats3(o + 12)
        let weight = SIMD4<Float>(w.x, w.y, w.z, 1 - w.x - w.y - w.z)
        weights.append(weight)
        let selectors = try prm.bytes(o + 24, 4)
        var pick = SIMD4<Int32>(0, 0, 0, 0)
        for k in 0..<4 where weight[k] != 0 {
            let local = Int(selectors[k]) / 3
            guard local < remap.count, remap[local] < boneCount else { throw GameError("Bad bone pick.") }
            pick[k] = Int32(remap[local])
        }
        picks.append(pick)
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

    let uvSource = SCNGeometrySource(textureCoordinates: uvs)
    let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
    let node = SCNNode(geometry: geometry(points, uvSource, element, material))
    return Part(points: points, weights: weights, bones: picks, uvs: uvSource, triangles: element, material: material, node: node)
}

// MARK: Animation file

struct Track {
    let row: Int
    let sT: Int
    let sQ: Int
    let duration: Int
    let flags: Int
    let q: [Int]  // data, lookup, times
    let t: [Int]
}

struct Clip {
    let name: String
    let fit: Int
    let tracks: [Track]
    let length: Int
    let fps: Int?  // nil when the file has no sensible value

    var ticksPerSecond: Float { Float(fps ?? 30) }
    var timing: String { fps.map { "\($0) fps, from the game file" } ?? "30 fps (guess)" }
}

func quaternionMatrix(_ q: SIMD4<Float>) -> simd_float3x3 {
    let x = q.x, y = q.y, z = q.z, w = q.w
    let n = x * x + y * y + z * z + w * w
    let s: Float = n > 0 ? 2 / n : 0
    let row0 = SIMD3<Float>(1 - s * (y * y + z * z), s * (x * y - w * z), s * (x * z + w * y))
    let row1 = SIMD3<Float>(s * (x * y + w * z), 1 - s * (x * x + z * z), s * (y * z - w * x))
    let row2 = SIMD3<Float>(s * (x * z - w * y), s * (y * z + w * x), 1 - s * (x * x + y * y))
    return simd_float3x3(rows: [row0, row1, row2])
}

func quaternionMultiply(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    let x: Float = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y
    let y: Float = a.w * b.y + a.y * b.w + a.z * b.x - a.x * b.z
    let z: Float = a.w * b.z + a.z * b.w + a.x * b.y - a.y * b.x
    let w: Float = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z
    return SIMD4<Float>(x, y, z, w)
}

func quaternionBlend(_ first: SIMD4<Float>, _ b: SIMD4<Float>, _ amount: Float) -> SIMD4<Float> {
    var a = first
    var d = simd_dot(a, b)
    if d > 0.9 { return a + (b - a) * amount }
    if d < 0 {
        a = a * Float(-1)
        d = -d
    }
    let angle = acos(min(1, d))
    let sine = sin(angle)
    if sine < 0.000001 { return a + (b - a) * amount }
    return a * (sin((1 - amount) * angle) / sine) + b * (sin(amount * angle) / sine)
}

struct AnimationFile {
    let d: [UInt8]
    private var tags: [Int: Int] = [:]
    private var payloads: [Int: Int] = [:]
    private var groups: [Int] = []

    init(_ data: [UInt8]) throws {
        d = data
        guard d.count > 16, d[0] == 0x4d, d[1] == 0x4e, d[2] == 0x41 else { throw GameError("Not an animation file.") }
        var child = try firstChild(0)
        let end = try d.u32(4) & 0x3fffffff
        while let c = child, c < end {
            let tag = try d.u32(c)
            if tag == 10 { groups.append(c) }
            if tags[tag] == nil {
                tags[tag] = c
                let flagged = try d.u32(c + 4) & 0xc0000000 != 0
                let skip = try flagged ? d.u32(c + 8) : 8
                payloads[tag] = c + skip
            }
            let length = try d.u32(c + 4) & 0x3fffffff
            guard length >= 8 else { throw GameError("Bad animation file.") }
            child = c + length
        }
    }

    private func firstChild(_ h: Int) throws -> Int? {
        let flags = try d.u32(h + 4)
        if flags & 0x80000000 == 0 { return nil }
        if flags & 0x40000000 == 0 { return h + 0x10 }
        let extra = try d.u32(h + 0x10)
        return h + 0x14 + 4 * extra
    }

    private func block(_ tag: Int) throws -> Int {
        guard let offset = payloads[tag] else { throw GameError("Animation data is missing.") }
        return offset
    }

    // Rows of {group, model entry, fitting offset}.
    private func bindings() throws -> [(group: Int, entry: Int, fit: Int)] {
        guard let header = tags[14], let start = payloads[14] else { return [] }
        let size = try d.u32(header + 4) & 0x3fffffff
        var result: [(group: Int, entry: Int, fit: Int)] = []
        for i in 0..<max(0, (size - (start - header)) / 12) {
            let o = start + 12 * i
            result.append((group: try d.u32(o), entry: try d.u32(o + 4), fit: try d.u32(o + 8)))
        }
        return result
    }

    private func clips(group: Int, fit: Int, bones: [Bone], rows: [UInt8]) throws -> [Clip] {
        guard group < groups.count, let sub = try firstChild(groups[group]) else { return [] }
        let count = try d.u32(sub)
        let flagged = try d.u32(sub + 4) & 0xc0000000 != 0
        let skip = try flagged ? d.u32(sub + 8) : 8
        let records = try block(5)
        var result: [Clip] = []
        for i in 0..<min(count, 500) {
            let recordOffset = try d.u32(sub + skip + 4 * i)
            let record = records + recordOffset
            let listOffset = try d.u32(record + 0x80)
            let list = records + listOffset
            var tracks: [Track] = []
            var length = 0
            let trackCount = try d.u32(list)
            for k in 0..<min(trackCount, 128) {
                let trackOffset = try d.u32(list + 4 + 4 * k)
                let t = records + trackOffset
                let joints = try block(4)
                let jointOffset = try d.u32(t)
                let joint = joints + jointOffset
                let id = Int(try d.bytes(joint, 1)[0])
                if id >= rows.count { continue }
                let row = Int(rows[id])
                if row >= bones.count || bones[row].name != d.text(joint + 1, limit: 32) { continue }
                let flags = try d.u16(t + 10)
                var q: [Int] = []
                var move: [Int] = []
                if flags & 0x10 == 0 {
                    for n in 0..<3 { q.append(try d.u32(t + 0x0c + 4 * n)) }
                }
                if flags & 0x08 == 0, flags & 0x04 != 0 {
                    for n in 0..<3 { move.append(try d.u32(t + 0x18 + 4 * n)) }
                }
                let duration = try d.u16(t + 8)
                length = max(length, duration)
                tracks.append(Track(row: row, sT: try d.u16(t + 4), sQ: try d.u16(t + 6),
                                    duration: duration, flags: flags, q: q, t: move))
            }
            if !tracks.isEmpty, length > 0 {
                let stored = try d.u32(record + 0x6c)
                result.append(Clip(name: d.text(record, limit: 32), fit: fit, tracks: tracks, length: length,
                                   fps: (1...120).contains(stored) ? stored : nil))
            }
        }
        return result
    }

    // Animations made for this model; if the level lists none, any that fit its bones.
    func clips(for entry: Int, bones: [Bone], rows: [UInt8]) throws -> [Clip] {
        var result: [Clip] = []
        for binding in try bindings() where binding.entry == entry {
            result += try clips(group: binding.group, fit: binding.fit, bones: bones, rows: rows)
        }
        if !result.isEmpty { return result }
        for group in groups.indices {
            let found = (try? clips(group: group, fit: 0, bones: bones, rows: rows)) ?? []
            result += found.filter { $0.tracks.count > bones.count / 2 }
            if result.count >= 200 { break }
        }
        return result
    }

    // One named clip from another model's set. The skeletons match by bone name.
    func borrow(_ name: String, bones: [Bone], rows: [UInt8]) -> Clip? {
        for binding in (try? bindings()) ?? [] {
            let found = (try? clips(group: binding.group, fit: binding.fit, bones: bones, rows: rows)) ?? []
            if let clip = found.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }),
               clip.tracks.count > bones.count / 2 {
                return clip
            }
        }
        return nil
    }

    // Packed list of small numbers, most significant bit first.
    private func look(_ offset: Int, _ index: Int) throws -> Int {
        if index == 0 { return 0 }
        let start = try block(6)
        let base = start + offset
        let width = Int(try d.bytes(base, 1)[0])
        guard width > 0, width <= 24 else { throw GameError("Bad animation data.") }
        let bit = (index - 1) * width
        let b = try d.bytes(base + 1 + bit / 8, 3)
        let value = (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8)
        return Int((value >> UInt32(32 - bit % 8 - width)) & ((UInt32(1) << UInt32(width)) - 1))
    }

    private func key(_ source: [Int], _ time: Float, _ duration: Int) throws -> (index: Int, blend: Float?) {
        let k = try look(source[1], Int(time))
        let start = try look(source[2], k)
        if start == duration { return (k, nil) }
        let next = try look(source[2], k + 1)
        if next == start { return (k, nil) }
        return (k, (time - Float(start)) / Float(next - start))
    }

    private func rotation(_ track: Track, _ data: Int, _ index: Int) throws -> SIMD4<Float> {
        let start = try block(7)
        let base = start + data
        var q = SIMD4<Float>(0, 0, 0, 1)
        if track.flags & 1 != 0 {
            for n in 0..<4 {
                let raw = try d.u16(base + 8 * index + 2 * n)
                q[n] = Float(Int16(bitPattern: UInt16(raw))) / 32512
            }
        } else {
            let raw = try d.bytes(base + 4 * index, 4)
            for n in 0..<4 { q[n] = Float(Int8(bitPattern: raw[n])) / 127 }
        }
        return q
    }

    func sample(_ track: Track, fit: Int, time: Float, rest: Bone) throws -> (q: SIMD4<Float>, t: SIMD3<Float>) {
        let now = max(0, min(Float(track.duration), time))
        var move = rest.t
        if track.flags & 0x08 != 0 {
            let start = try block(11)
            move = try d.floats3(start + 12 * track.sT)
        } else if track.t.count == 3 {
            let found = try key(track.t, now, track.duration)
            let start = try block(8)
            let base = start + track.t[0]
            move = try d.floats3(base + 12 * found.index)
            if let blend = found.blend {
                let next = try d.floats3(base + 12 * (found.index + 1))
                move += (next - move) * blend
            }
        }
        var turn = rest.q
        if track.flags & 0x10 != 0 {
            let start = try block(13)
            turn = try d.floats4(start + 16 * track.sQ)
        } else if track.q.count == 3 {
            let found = try key(track.q, now, track.duration)
            turn = try rotation(track, track.q[0], found.index)
            if let blend = found.blend {
                turn = quaternionBlend(turn, try rotation(track, track.q[0], found.index + 1), blend)
            }
        }
        if fit != 0, let fitting = payloads[15] {
            let o = fitting + fit - 1 + 28 * track.row
            turn = quaternionMultiply(turn, try d.floats4(o))
            move += try d.floats3(o + 16)
        }
        return (turn, move)
    }
}

// MARK: Model

final class CharacterModel: Identifiable {
    let scene = SCNScene()
    let camera = SCNNode()
    let clips: [Clip]
    let skipped: Int
    let body: SCNNode
    private let parts: [Part]
    let bones: [Bone]
    private(set) var joints: [SIMD3<Float>] = []  // where each bone was in the last pose
    private let animation: AnimationFile?

    init(body: SCNNode, parts: [Part], bones: [Bone], animation: AnimationFile?, clips: [Clip], skipped: Int) {
        self.body = body
        self.parts = parts
        self.bones = bones
        self.animation = animation
        self.clips = clips
        self.skipped = skipped
    }

    func play(_ index: Int, speed: Double) {
        body.removeAllActions()
        guard clips.indices.contains(index) else {
            for part in parts { part.node.geometry = geometry(part.points, part.uvs, part.triangles, part.material) }
            return
        }
        let clip = clips[index]
        let rate: Float = clip.ticksPerSecond * Float(speed)
        let action = SCNAction.customAction(duration: TimeInterval(Float(clip.length) / rate)) { [weak self] _, elapsed in
            self?.pose(clip, time: Float(elapsed) * rate)
        }
        body.runAction(.repeatForever(action))
    }

    // Where the right hand was after the last pose.
    private(set) var hand: (rotation: simd_float3x3, position: SIMD3<Float>)?

    func pose(_ clip: Clip, time: Float, upper: Clip? = nil, upperTime: Float = 0,
              blendTime: Float = 0, blend: Float = 0, upperOnly: Set<Int>? = nil) {
        guard let animation = animation else { return }
        var turns = bones.map { $0.q }
        var moves = bones.map { $0.t }
        // The upper-body clip goes second, so it wins for the bones it covers.
        // "blend" then mixes in a second frame of it, for aiming between two heights.
        var layers: [(clip: Clip, time: Float, weight: Float)] = [(clip, time, 1)]
        if let upper = upper {
            layers.append((upper, upperTime, 1))
            if blend > 0.001 { layers.append((upper, blendTime, blend)) }
        }
        for (number, layer) in layers.enumerated() {
            for track in layer.clip.tracks {
                // Some "upper body" clips also move the legs; "upperOnly" leaves those out.
                if number > 0, let allowed = upperOnly, !allowed.contains(track.row) { continue }
                guard let value = try? animation.sample(track, fit: layer.clip.fit, time: layer.time,
                                                        rest: bones[track.row]) else { continue }
                if layer.weight >= 1 {
                    turns[track.row] = value.q
                    moves[track.row] = value.t
                } else {
                    turns[track.row] = quaternionBlend(turns[track.row], value.q, layer.weight)
                    moves[track.row] += (value.t - moves[track.row]) * layer.weight
                }
            }
        }

        var rotations: [simd_float3x3] = []
        var positions: [SIMD3<Float>] = []
        var matrices: [simd_float3x3] = []
        var offsets: [SIMD3<Float>] = []
        for (i, bone) in bones.enumerated() {
            var rotation = matrix_identity_float3x3
            var position = SIMD3<Float>(0, 0, 0)
            if bone.parent >= 0 {
                rotation = rotations[bone.parent] * quaternionMatrix(turns[i])
                position = rotations[bone.parent] * moves[i] + positions[bone.parent]
            }
            rotations.append(rotation)
            positions.append(position)
            let skin = rotation * bone.restR.transpose
            matrices.append(skin)
            offsets.append(position - skin * bone.restT)
        }
        if let index = bones.firstIndex(where: { $0.name == "RIGHT_HAND" }) {
            hand = (rotations[index], positions[index])
        }
        joints = positions

        for part in parts {
            var posed = part.points
            for v in 0..<posed.count {
                var sum = SIMD3<Float>(0, 0, 0)
                for k in 0..<4 {
                    let weight = part.weights[v][k]
                    if weight == 0 { continue }
                    let bone = Int(part.bones[v][k])
                    sum += (matrices[bone] * part.points[v] + offsets[bone]) * weight
                }
                posed[v] = sum
            }
            part.node.geometry = geometry(posed, part.uvs, part.triangles, part.material)
        }
    }
}

func buildModel(_ prm: [UInt8], anm: [UInt8]?, tex: [UInt8], textures: [Texture],
                texture: Int, image: CGImage) throws -> CharacterModel? {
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
    guard let head = best.first else { return nil }
    best = try closeUpParts(prm, best)

    let (bones, rows) = try skeleton(prm, head)
    // Each part names its own texture; parts that share one share a material.
    var materials: [Int: SCNMaterial] = [:]
    func material(for id: Int) -> SCNMaterial {
        if let ready = materials[id] { return ready }
        let result = SCNMaterial()
        result.lightingModel = .constant
        result.isDoubleSided = true
        if id == texture {
            result.diffuse.contents = image
        } else if let info = textures.first(where: { $0.id == id }), let other = try? decodeTexture(tex, info) {
            result.diffuse.contents = other
        } else {
            result.diffuse.contents = UIColor.gray
        }
        materials[id] = result
        return result
    }

    let body = SCNNode()
    var parts: [Part] = []
    var all: [SIMD3<Float>] = []
    var skipped = 0
    for entry in best {
        let materialID = try prm.u32(entry + 0x04) & 0x7ff
        guard let part = try? readPart(prm, entry, boneCount: bones.count, material: material(for: materialID)) else {
            skipped += 1
            continue
        }
        body.addChildNode(part.node)
        parts.append(part)
        all += part.points
    }
    if parts.isEmpty { throw GameError("This character's parts couldn't be read.") }

    let xs = all.map { $0.x }, ys = all.map { $0.y }, zs = all.map { -$0.z }
    let height = (ys.max() ?? 0) - (ys.min() ?? 0)
    body.position = SCNVector3(-((xs.min() ?? 0) + (xs.max() ?? 0)) / 2,
                               -((ys.min() ?? 0) + (ys.max() ?? 0)) / 2,
                               -((zs.min() ?? 0) + (zs.max() ?? 0)) / 2)

    var animation: AnimationFile?
    var clips: [Clip] = []
    if let anm = anm, let file = try? AnimationFile(anm) {
        animation = file
        clips = (try? file.clips(for: head, bones: bones, rows: rows)) ?? []
    }

    let model = CharacterModel(body: body, parts: parts, bones: bones, animation: animation,
                               clips: clips, skipped: skipped)
    model.camera.camera = SCNCamera()
    model.camera.camera?.zFar = Double(height) * 20
    model.camera.position = SCNVector3(0, 0, height * 2)
    model.scene.background.contents = UIColor(white: 0.12, alpha: 1)
    model.scene.rootNode.addChildNode(body)
    model.scene.rootNode.addChildNode(model.camera)
    return model
}

// A character chain holds a close-up model and a far-away one. Offset 0x30 says which
// distances each part is for, and bit 0x80 marks the close-up ones.
func closeUpParts(_ prm: [UInt8], _ chain: [Int]) throws -> [Int] {
    var near: [Int] = []
    for entry in chain where try prm.u32(entry + 0x30) & 0x80 != 0 { near.append(entry) }
    return near.isEmpty ? chain : near
}

// MARK: - Hero

struct Gun {
    enum Kind { case sidearm, long, melee, thrown, item }
    let name: String
    let node: SCNNode
    let kind: Kind
    let magazine: Int
    let spare: Int  // rounds carried besides the magazine, at the start
    let delay: Float  // seconds between shots or swings
    var automatic = false  // keeps firing while the button is down
    var damage = 0  // per bullet, pellet, swing or burn
    var pellets = 1
    var oneByOne = false  // reloads a shell at a time
    var aimClip = "UB_Aim_Gun"
    var reload = "UB_Reload_Pistol"
    var isRifle: Bool { kind == .long }  // held with both hands
    var shoots: Bool { kind == .sidearm || kind == .long }
}

final class Hero {
    private let model: CharacterModel
    private let stand: Clip?
    private let walk: Clip?
    private let run: Clip?
    private let fall: Clip?
    private let jump: Clip?
    private let sneak: Clip?
    private let sneakWalk: Clip?
    private let sneakRun: Clip?
    private var playing = ""
    private var time: Float = 0
    private var upperPlaying = ""
    private var upperTime: Float = 0
    private(set) var guns: [Gun] = []
    var icons: [String: UIImage] = [:]  // the game's own weapon pictures, by gun name
    var sights: [String: UIImage] = [:]  // and its crosshairs
    var fireImage: UIImage?
    private var held = -1  // -1 is empty hands
    private var rounds: [Int] = []
    private var spares: [Int] = []
    var heldIndex: Int { held }
    var spare: Int {
        get { held < 0 ? 0 : spares[held] }
        set { if held >= 0 { spares[held] = newValue } }
    }
    private var back: Clip?
    private var left: Clip?
    private var right: Clip?
    private var sneakBack: Clip?
    var gun: Gun? { held < 0 ? nil : guns[held] }
    var loaded: Int {
        get { held < 0 ? 0 : rounds[held] }
        set { if held >= 0 { rounds[held] = newValue } }
    }
    var reloadTime: Float {
        guard let gun = gun, let clip = reloadClip(gun) else { return 1.5 }
        return Float(clip.length) / clip.ticksPerSecond
    }

    private func clip(_ name: String) -> Clip? {
        model.clips.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    private func reloadClip(_ gun: Gun) -> Clip? {
        clip(gun.reload) ?? clip(gun.isRifle ? "UB_Reload_Rifle" : "UB_Reload_Pistol")
    }

    // A thrown bottle leaves his hand until the next one comes out.
    func showHeld(_ on: Bool) {
        if held >= 0 { guns[held].node.isHidden = !on }
    }

    func flash(_ on: Bool) {
        for (i, gun) in guns.enumerated() {
            gun.node.childNode(withName: "flash", recursively: false)?.isHidden = !(on && i == held)
        }
    }
    var node: SCNNode { model.body }

    // Everything back to what you start with.
    func restock() {
        for (i, gun) in guns.enumerated() {
            rounds[i] = gun.magazine
            spares[i] = gun.spare
        }
        showHeld(true)
    }

    // Falls over. "progress" runs from 0 to 1.
    func die(_ progress: Float) {
        guard let clip = clip("Die_Backwards") ?? clip("Die_Forward") ?? clip("Die_On_Spot") else { return }
        model.pose(clip, time: min(1, progress) * Float(clip.length))
        showHeld(false)
        playing = ""
    }

    func add(_ gun: Gun) {
        gun.node.isHidden = true
        node.addChildNode(gun.node)
        guns.append(gun)
        rounds.append(gun.magazine)
        spares.append(gun.spare)
    }

    // Empty hands, then each gun in turn. Returns what's held now.
    func nextGun() {
        select(held + 1 < guns.count ? held + 1 : -1)
    }

    func select(_ index: Int) {
        guard index >= -1, index < guns.count else { return }
        held = index
        for (i, gun) in guns.enumerated() { gun.node.isHidden = i != held }
    }

    init(_ model: CharacterModel) {
        self.model = model
        func find(_ name: String) -> Clip? {
            model.clips.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        stand = find("Stand")
        walk = find("Walk_Forward")
        run = find("Run_Forward")
        fall = find("Fall")
        jump = find("Jump")
        sneak = find("Sneak_Stand")
        sneakWalk = find("Sneak_Walk_Forward")
        sneakRun = find("Sneak_Run_Forward")
        back = find("Walk_Backwards")
        left = find("Run_Left")
        right = find("Run_Right")
        sneakBack = find("Sneak_Walk_Backwards")
    }

    enum Motion { case stand, walk, run, fall, jump, sneak, sneakWalk, sneakRun, back, left, right, sneakBack }

    // "aim" is how far up or down you're pointing (radians); "reload" runs from 0 to 1.
    func animate(_ motion: Motion, _ step: Float, speed: Float, aim: Float? = nil, reload: Float? = nil,
                 action: Float? = nil, windup: Float? = nil) {
        let wanted: Clip?
        switch motion {
        case .stand: wanted = stand
        case .walk: wanted = walk
        case .run: wanted = run
        case .fall: wanted = fall
        case .jump: wanted = jump
        case .sneak: wanted = sneak
        case .sneakWalk: wanted = sneakWalk
        case .sneakRun: wanted = sneakRun
        case .back: wanted = back
        case .left: wanted = left
        case .right: wanted = right
        case .sneakBack: wanted = sneakBack
        }
        guard let clip = wanted else { return }
        if clip.name != playing {
            playing = clip.name
            time = 0
        }
        time += step * clip.ticksPerSecond * speed
        // A jump plays once and holds; everything else loops.
        time = motion == .jump ? min(time, Float(clip.length)) : time.truncatingRemainder(dividingBy: Float(clip.length))
        if held < 0 {
            model.pose(clip, time: time)
            return
        }

        let gun = guns[held]
        if gun.kind == .item {
            // Carried at his side; using it brings both hands in.
            if let progress = action, let use = self.clip("UB_Get_Item") {
                model.pose(clip, time: time, upper: use, upperTime: progress * Float(use.length))
            } else {
                model.pose(clip, time: time, upper: self.clip("UB_Hold_Medikit"), upperTime: 0)
            }
        } else if let progress = action, gun.kind == .thrown, let throwing = self.clip("Throw") {
            // Let go: the whole body crouches, jumps and throws overhand.
            model.pose(throwing, time: progress * Float(throwing.length))
        } else if let progress = action,
                  let swing = self.clip("CC_Punch_Head_01") ?? self.clip("UB_Punch_Baseballbat") {
            // Standing still he puts his whole body into the swing; on the move only the top half does.
            let still = motion == .stand || motion == .sneak
            let top = still ? nil : self.clip("UB_Aim_Rifle").map { aim in Set(aim.tracks.map { $0.row }) }
            model.pose(clip, time: time, upper: swing, upperTime: progress * Float(swing.length), upperOnly: top)
        } else if let held = windup, let upper = self.clip("UB_Throw") {
            // Winding up: the arm goes back and stays there until you let go.
            model.pose(clip, time: time, upper: upper,
                       upperTime: min(Float(upper.length), held * upper.ticksPerSecond))
        } else if !gun.shoots {
            model.pose(clip, time: time)
        } else if let progress = reload, let upper = reloadClip(gun) {
            model.pose(clip, time: time, upper: upper, upperTime: progress * Float(upper.length - 1))
        } else if let pitch = aim, let upper = self.clip(gun.aimClip) ?? self.clip("UB_Aim_Rifle"),
                  upper.length > 292 {
            // The aim animation is a grid of poses. These frames face straight ahead,
            // each at the height (in degrees) written next to it.
            let rows: [(angle: Float, frame: Float)] = gun.isRifle
                ? [(-81, 292), (-46, 97), (-3, 32), (36, 162), (63, 227)]
                : [(-87, 292), (-53, 97), (-3, 32), (35, 162), (71, 227)]
            let angle = max(rows[0].angle, min(rows[4].angle, pitch * 180 / Float.pi))
            var low = 0
            while low < 3, angle > rows[low + 1].angle { low += 1 }
            let part = (angle - rows[low].angle) / (rows[low + 1].angle - rows[low].angle)
            model.pose(clip, time: time, upper: upper, upperTime: rows[low].frame,
                       blendTime: rows[low + 1].frame, blend: part)
        } else {
            var wantedUpper = "UB_Hold_Gun"
            if gun.isRifle {
                wantedUpper = "UB_Hold_Rifle"
                if motion == .run || motion == .sneakRun { wantedUpper = "UB_Run_Rifle" }
                if motion == .sneak { wantedUpper = "UB_Hold_Rifle_Crouching" }
            }
            let upper = self.clip(wantedUpper)
            if let upper = upper {
                if upper.name != upperPlaying {
                    upperPlaying = upper.name
                    upperTime = 0
                }
                upperTime = (upperTime + step * upper.ticksPerSecond * speed)
                    .truncatingRemainder(dividingBy: Float(upper.length))
                // Arms that swing with the legs stay in step with them.
                if upper.length == clip.length { upperTime = time }
            }
            model.pose(clip, time: time, upper: upper, upperTime: upperTime)
        }

        if let hand = model.hand {
            gun.node.simdTransform = gripTransform(hand.rotation, hand.position)
        }
    }
}

// Where a gun goes for a given right hand.
func gripTransform(_ rotation: simd_float3x3, _ position: SIMD3<Float>) -> simd_float4x4 {
    // How the game's grip points line up with the hand bone.
    let grip = simd_float3x3(rows: [SIMD3<Float>(0, 0, 1), SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0)])
    let mirror = simd_float3x3(diagonal: SIMD3<Float>(1, 1, -1))  // the game's Z points the other way
    let turn = mirror * (rotation * grip) * mirror
    return simd_float4x4(SIMD4<Float>(turn.columns.0, 0), SIMD4<Float>(turn.columns.1, 0),
                         SIMD4<Float>(turn.columns.2, 0), SIMD4<Float>(position.x, position.y, -position.z, 1))
}

// The skinned mesh hanging under the object called "Hero".
func buildHero(_ prm: [UInt8], _ anm: [UInt8], _ tex: [UInt8], _ textures: [Int: Texture],
               _ objects: [Placed]) throws -> Hero? {
    var head: Int?
    for object in objects where object.parent >= 0 && object.mesh > 0 && object.mesh + 0xa0 <= prm.count {
        let parent = objects[object.parent]
        if parent.name == "Hero", parent.kind == 0x100001, !parent.hidden,
           try prm.u32(object.mesh) == 0x00010100 {
            head = object.mesh
            break
        }
    }
    guard let first = head else { return nil }

    var chain: [Int] = []
    var entry = first
    while entry > 0, entry + 0xa0 <= prm.count, !chain.contains(entry), try prm.u32(entry) == 0x00010100 {
        chain.append(entry)
        entry = try prm.u32(entry + 0x08) & 0x01ffffff
    }

    let (bones, rows) = try skeleton(prm, first)
    let body = SCNNode()
    var parts: [Part] = []
    var materials: [Int: SCNMaterial] = [:]
    for part in try closeUpParts(prm, chain) {
        let id = try prm.u32(part + 0x04) & 0x7ff
        let material = materials[id] ?? SCNMaterial()
        if materials[id] == nil {
            material.lightingModel = .constant
            material.isDoubleSided = true
            if let info = textures[id], let image = try? decodeTexture(tex, info) {
                material.diffuse.contents = image
            } else {
                material.diffuse.contents = UIColor.gray
            }
            // The level's light is baked in, so dim him a bit to match.
            material.multiply.contents = UIColor(white: 0.8, alpha: 1)
            materials[id] = material
        }
        let built = try readPart(prm, part, boneCount: bones.count, material: material)
        body.addChildNode(built.node)
        parts.append(built)
    }
    if parts.isEmpty { return nil }

    let animation = try AnimationFile(anm)
    var clips = try animation.clips(for: first, bones: bones, rows: rows)
    // His own set has no falling over, so borrow the soldiers'.
    if !clips.contains(where: { $0.name.caseInsensitiveCompare("Die_Backwards") == .orderedSame }),
       let fall = animation.borrow("Die_Backwards", bones: bones, rows: rows) {
        clips.append(fall)
    }
    let hero = Hero(CharacterModel(body: body, parts: parts, bones: bones, animation: animation,
                                   clips: clips, skipped: 0))
    // Magazine sizes and fire rates are our own numbers, not the game's.
    if let node = try? buildGun(prm, tex, textures, objects, "GunBeretta92") {
        hero.add(Gun(name: "Pistol", node: node, kind: .sidearm, magazine: 17, spare: 90, delay: 0.22, damage: 30))
    }
    if let node = try? buildGun(prm, tex, textures, objects, "RifleKalasnikovAK2K") {
        hero.add(Gun(name: "AK", node: node, kind: .long, magazine: 30, spare: 180, delay: 0.1, automatic: true,
                     damage: 20, aimClip: "UB_Aim_Rifle", reload: "UB_Reload_Rifle"))
    }
    // Shotgun and revolver counts are the ones on screen in the PC game.
    if let node = try? buildGun(prm, tex, textures, objects, "RifleFranchiSpas12") {
        hero.add(Gun(name: "Shotgun", node: node, kind: .long, magazine: 8, spare: 52, delay: 0.3, damage: 20,
                     pellets: 5, oneByOne: true, aimClip: "UB_Aim_Pumpgun", reload: "UB_Reload_Pumpgun"))
    }
    if let node = try? buildGun(prm, tex, textures, objects, "Magnum44") {
        hero.add(Gun(name: "Revolver", node: node, kind: .sidearm, magazine: 6, spare: 24, delay: 0.45, damage: 60,
                     reload: "UB_Reload_Magnum"))
    }
    if let node = try? buildGun(prm, tex, textures, objects, "MonkeyWrench") {
        hero.add(Gun(name: "Wrench", node: node, kind: .melee, magazine: 0, spare: 0, delay: 0.6, damage: 50))
    }
    if let node = try? buildGun(prm, tex, textures, objects, "Molotov") {
        hero.add(Gun(name: "Molotov", node: node, kind: .thrown, magazine: 10, spare: 0, delay: 0.9, damage: 15))
    }
    if let node = try? buildGun(prm, tex, textures, objects, "FragGrenade") {
        hero.add(Gun(name: "Grenade", node: node, kind: .thrown, magazine: 5, spare: 0, delay: 0.9, damage: 120))
    }
    // For a medkit, "magazine" is how many you carry. Eight, as at the start of the PC clip.
    if let node = try? buildGun(prm, tex, textures, objects, "FirstAid_Large") {
        hero.add(Gun(name: "Medkit", node: node, kind: .item, magazine: 8, spare: 0, delay: 0.6))
    }
    return hero
}

// A round soft-edged dot, drawn by us, for flashes and bullet marks.
func dotImage(_ inner: UIColor, _ outer: UIColor) -> UIImage {
    let size = CGSize(width: 64, height: 64)
    return UIGraphicsImageRenderer(size: size).image { context in
        let colors = [inner.cgColor, outer.cgColor] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors,
                                        locations: [0.25, 1]) else { return }
        let middle = CGPoint(x: 32, y: 32)
        context.cgContext.drawRadialGradient(gradient, startCenter: middle, startRadius: 0,
                                             endCenter: middle, endRadius: 32, options: [])
    }
}

func dotPlane(_ width: CGFloat, _ image: UIImage) -> SCNPlane {
    let plane = SCNPlane(width: width, height: width)
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.diffuse.contents = image
    material.isDoubleSided = true
    material.writesToDepthBuffer = false
    plane.materials = [material]
    return plane
}

func muzzleFlash() -> SCNNode {
    let image = dotImage(UIColor(red: 1, green: 0.95, blue: 0.7, alpha: 1),
                         UIColor(red: 1, green: 0.5, blue: 0, alpha: 0))
    let plane = dotPlane(24, image)
    plane.firstMaterial?.blendMode = .add
    let node = SCNNode(geometry: plane)
    node.name = "flash"
    node.constraints = [SCNBillboardConstraint()]
    node.isHidden = true
    return node
}

// A weapon in the level is a group holding its model and a "PosBox_Hand" marking the grip.
// The result is measured from that grip.
func buildGun(_ prm: [UInt8], _ tex: [UInt8], _ textures: [Int: Texture],
              _ objects: [Placed], _ group: String) throws -> SCNNode? {
    for (number, parent) in objects.enumerated() where parent.name == group {
        let children = objects.filter { $0.parent == number }
        guard let grip = children.first(where: { $0.name.lowercased() == "posbox_hand" }),
              let model = children.first(where: { !$0.name.lowercased().hasPrefix("posbox") && $0.mesh > 0 })
        else { continue }

        let toGroup = parent.rotation.transpose
        let turn = toGroup * model.rotation
        let shift = toGroup * (model.position - parent.position)
        let gripTurn = toGroup * grip.rotation
        let gripShift = toGroup * (grip.position - parent.position)

        // The chain holds copies for near and far. Keep the most detailed set.
        var chain: [Int] = []
        var entry = model.mesh
        while entry > 0, entry + 0x7c <= prm.count, !chain.contains(entry), try prm.u32(entry) != 0x00010100 {
            chain.append(entry)
            entry = try prm.u32(entry + 0x08) & 0x01ffffff
        }
        var sizes: [Int: Int] = [:]
        for part in chain {
            let mask = try prm.u32(part + 0x30)
            let points = try prm.u16(part + 0x0e)
            sizes[mask, default: 0] += points
        }
        guard let best = sizes.max(by: { $0.value < $1.value })?.key else { continue }

        // The bottle is in pieces with different masks, so take everything drawn up close.
        var wanted: [Int] = []
        for part in chain {
            let mask = try prm.u32(part + 0x30)
            if group == "Molotov" ? mask & 1 != 0 : mask == best { wanted.append(part) }
        }
        let node = SCNNode()
        for part in wanted {
            let slot = try prm.u32(part + 0x04) & 0x7ff
            guard let info = textures[slot] else { continue }
            let count = try prm.u16(part + 0x0e)
            let start = try prm.u32(part + 0x14)
            var points: [SCNVector3] = []
            var uvs: [CGPoint] = []
            for i in 0..<count {
                let o = start + 36 * i
                let local = try prm.floats3(o)
                let inGroup = turn * local + shift
                let p = gripTurn.transpose * (inGroup - gripShift)
                points.append(SCNVector3(p.x, p.y, -p.z))
                let u = try prm.float(o + 28)
                let v = try prm.float(o + 32)
                uvs.append(CGPoint(x: CGFloat(u), y: CGFloat(v)))
            }
            var cursor = try prm.u32(part + 0x3c)
            let strips = try prm.u16(cursor)
            cursor += 2
            var indices: [UInt16] = []
            for _ in 0..<strips {
                let length = try prm.u16(cursor)
                cursor += 2
                var strip: [Int] = []
                for _ in 0..<length {
                    let index = try prm.u16(cursor)
                    guard index < count else { throw GameError("Bad triangle data.") }
                    strip.append(index)
                    cursor += 2
                }
                for j in 0..<max(0, length - 2) {
                    let a = strip[j], b = strip[j + 1], c = strip[j + 2]
                    if a == b || b == c || a == c { continue }
                    indices.append(contentsOf: (j % 2 == 1 ? [b, a, c] : [a, b, c]).map { UInt16($0) })
                }
            }
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.isDoubleSided = true
            material.diffuse.contents = try decodeTexture(tex, info)
            material.diffuse.wrapS = .repeat
            material.diffuse.wrapT = .repeat
            material.multiply.contents = UIColor(white: 0.8, alpha: 1)
            let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: points),
                                              SCNGeometrySource(textureCoordinates: uvs)],
                                    elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            shape.materials = [material]
            node.addChildNode(SCNNode(geometry: shape))
        }
        if let exit = children.first(where: { $0.name == "PosBox_MuzzleExit" }) {
            let inGroup = toGroup * (exit.position - parent.position)
            let p = gripTurn.transpose * (inGroup - gripShift)
            let flash = muzzleFlash()
            flash.simdPosition = SIMD3<Float>(p.x, p.y, -p.z)
            node.addChildNode(flash)
        }
        return node
    }
    return nil
}

// MARK: - Soldiers

final class Soldier {
    let model: CharacterModel
    let group: String  // the part of the mission he belongs to
    private let gun: SCNNode?
    private var health = 100
    private var clip: Clip?
    private var time: Float = 0
    private var looping = true
    private var waiting: Float = 0  // time not yet animated
    private var finished = false  // lying dead, nothing left to move
    var node: SCNNode { model.body }
    var alive: Bool { health > 0 }
    var armed: Bool { gun != nil }
    var ready: Bool { alive && looping }  // not in the middle of being hit

    // What he knows about you.
    var alert = false
    var sees = false
    var lookIn = Float.random(in: 0..<0.3)  // time until he looks for you again
    var lost: Float = 0  // how long you've been out of sight
    var wait: Float = 0  // time until he can shoot
    var burst = 0  // shots left in this burst
    var flashLeft: Float = 0
    private var aiming = false

    init(_ model: CharacterModel, gun: SCNNode?, group: String) {
        self.model = model
        self.gun = gun
        self.group = group
        if let gun = gun { model.body.addChildNode(gun) }
        stand(start: Float.random(in: 0..<50))
    }

    private func find(_ names: [String]) -> Clip? {
        for name in names {
            if let found = model.clips.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                return found
            }
        }
        return nil
    }

    private func stand(start: Float) {
        clip = find(gun != nil ? ["Stand_Relaxed_Rifle", "Stand_Tense_Rifle"] : ["Stand_Relaxed", "Stand_Tense"])
        time = start
        looping = true
        pose()
    }

    // Turns to face the spot and brings the rifle up.
    func aim(at target: SIMD3<Float>, _ step: Float) {
        guard ready else { return }
        let to = target - node.simdPosition
        // Read the heading from the orientation: Euler angles can come back flipped.
        let facing = node.simdOrientation.act(SIMD3<Float>(0, 0, 1))
        let heading = atan2(facing.x, facing.z)
        let turn = atan2(to.x, to.z) - heading
        node.simdEulerAngles = SIMD3<Float>(0, heading + atan2(sin(turn), cos(turn)) * min(1, step * 8), 0)
        if !aiming, let up = find(["Shoot_Pose_Rifle01", "Stand_Tense_Rifle", "Stand_Alert"]) {
            aiming = true
            clip = up
            time = 0
            pose()
        }
    }

    // Lowers the rifle and forgets about you.
    // Something tipped him off. He needs a moment before he can shoot.
    func warn() {
        if alert { return }
        alert = true
        wait = Float.random(in: 0.7...1.4)
    }

    func relax() {
        lost = 0
        alert = false
        sees = false
        burst = 0
        flash(false)
        if aiming && alive && looping {
            aiming = false
            stand(start: 0)
        }
    }

    func flash(_ on: Bool) {
        gun?.childNode(withName: "flash", recursively: false)?.isHidden = !on
    }

    private func pose() {
        guard let clip = clip else { return }
        let at = looping ? time.truncatingRemainder(dividingBy: Float(clip.length)) : min(time, Float(clip.length))
        model.pose(clip, time: at)
        if let gun = gun, let hand = model.hand { gun.simdTransform = gripTransform(hand.rotation, hand.position) }
    }

    func update(_ step: Float, far: Float) {
        if finished { return }
        waiting += step
        // Skinning is the slow part: idle men move at a lower rate, distant ones rarely.
        let busy = !looping
        if waiting < (far > 4000 ? 0.5 : (busy ? 0.033 : 0.08)) { return }
        guard let playing = clip else { return }
        time += waiting * playing.ticksPerSecond
        waiting = 0
        if !looping, time >= Float(playing.length) {
            if !alive {
                time = Float(playing.length)
                pose()
                finished = true
                return
            }
            // Got over the hit.
            aiming = false
            clip = find(["Stand_Alert", "Stand_Tense_Rifle", "Stand_Relaxed_Rifle"])
            looping = true
            time = 0
        }
        pose()
    }

    // The nearest part of him a bullet passes through: how far along the shot, and which bone.
    func strike(_ start: SIMD3<Float>, _ direction: SIMD3<Float>) -> (distance: Float, bone: String)? {
        if !alive { return nil }
        let toCentre = node.simdPosition + SIMD3<Float>(0, 90, 0) - start
        let along = simd_dot(toCentre, direction)
        if along < 0 || simd_length(toCentre - direction * along) > 130 { return nil }

        var best: (distance: Float, bone: String)?
        let turn = node.simdOrientation
        let joints = model.joints.map { joint -> SIMD3<Float> in
            node.simdPosition + turn.act(SIMD3<Float>(joint.x, joint.y, -joint.z))
        }
        for (i, bone) in model.bones.enumerated() where i < joints.count && bone.parent >= 0 {
            if model.bones[bone.parent].name == "GROUND" { continue }
            let name = bone.name
            let radius: Float = name.contains("HEAD") ? 15
                : (name.contains("SPINE") || name.contains("PELVIS") || name.contains("NECK") ? 20 : 10)
            for k in 0...4 {
                let point = simd_mix(joints[bone.parent], joints[i], SIMD3<Float>(repeating: Float(k) / 4))
                let d = simd_dot(point - start, direction)
                if d > 0, simd_distance(point, start + direction * d) < radius, d < (best?.distance ?? .infinity) {
                    best = (d, name)
                }
            }
        }
        return best
    }

    func hit(_ damage: Int, bone: String, from shooter: SIMD3<Float>) {
        if !alive { return }
        warn()
        aiming = false
        burst = 0
        flash(false)
        let head = bone.contains("HEAD")
        health -= head ? damage * 3 : damage

        let facing = node.simdOrientation.act(SIMD3<Float>(0, 0, 1))
        let front = simd_dot(facing, shooter - node.simdPosition) > 0
        var names: [String]
        if health <= 0 {
            names = front ? ["Die_Backwards", "Die_Backwards_01"] : ["Die_Forward", "Die_Forward_01"]
            names.shuffle()
            names.append("Die_On_Spot")
        } else {
            let way = front ? "Front" : "Back"
            let side = bone.contains("LEFT") ? "Left" : "Right"
            if ["LEG", "THIGH", "KNEE", "FOOT", "CALF"].contains(where: { bone.contains($0) }) {
                names = ["Hit_Leg_\(way)_\(side)"]
            } else if ["SHOULDER", "ARM", "HAND"].contains(where: { bone.contains($0) }) {
                names = ["Hit_Shoulder_\(way)_\(side)"]
            } else {
                names = []
            }
            names.append("Hit_Torso_\(way)")
        }
        if let reaction = find(names) {
            clip = reaction
            time = 0
            looping = false
            waiting = 0
        } else if health <= 0 {
            node.isHidden = true
            finished = true
        }
    }
}

// Everyone the level lists under "Bad" who has a body.
func buildSoldiers(_ prm: [UInt8], _ anm: [UInt8], _ tex: [UInt8], _ textures: [Int: Texture],
                   _ objects: [Placed], _ solid: Solid) throws -> [Soldier] {
    let animation = try AnimationFile(anm)
    let rifle = try? buildGun(prm, tex, textures, objects, "RifleKalasnikovAK2K")
    var materials: [Int: SCNMaterial] = [:]
    var known: [Int: (bones: [Bone], clips: [Clip])] = [:]
    var taken = Set<Int>()
    var soldiers: [Soldier] = []

    for object in objects where object.parent >= 0 && object.mesh > 0 && object.mesh + 0xa0 <= prm.count {
        let man = objects[object.parent]
        if man.kind != 0x100001 || man.hidden || taken.contains(object.parent) { continue }
        if try prm.u32(object.mesh) != 0x00010100 { continue }
        var above = man.parent
        var bad = false
        var group = ""
        while above >= 0 {
            if objects[above].name == "Bad" {
                bad = true
                group = objects[above].parent >= 0 ? objects[objects[above].parent].name : "Bad"
                break
            }
            above = objects[above].parent
        }
        if !bad { continue }

        let first = object.mesh
        var chain: [Int] = []
        var entry = first
        while entry > 0, entry + 0xa0 <= prm.count, !chain.contains(entry), try prm.u32(entry) == 0x00010100 {
            chain.append(entry)
            entry = try prm.u32(entry + 0x08) & 0x01ffffff
        }
        let (bones, rows) = try skeleton(prm, first)
        if known[first] == nil {
            var found = try animation.clips(for: first, bones: bones, rows: rows)
            if !found.contains(where: { $0.name.caseInsensitiveCompare("Shoot_Pose_Rifle01") == .orderedSame }),
               let pose = animation.borrow("Shoot_Pose_Rifle01", bones: bones, rows: rows) {
                found.append(pose)
            }
            known[first] = (bones, found)
        }
        guard let shared = known[first] else { continue }

        let body = SCNNode()
        var parts: [Part] = []
        for part in try closeUpParts(prm, chain) {
            let id = try prm.u32(part + 0x04) & 0x7ff
            let material = materials[id] ?? SCNMaterial()
            if materials[id] == nil {
                material.lightingModel = .constant
                material.isDoubleSided = true
                if let info = textures[id], let image = try? decodeTexture(tex, info) {
                    material.diffuse.contents = image
                } else {
                    material.diffuse.contents = UIColor.gray
                }
                material.multiply.contents = UIColor(white: 0.8, alpha: 1)
                materials[id] = material
            }
            let built = try readPart(prm, part, boneCount: bones.count, material: material)
            body.addChildNode(built.node)
            parts.append(built)
        }
        if parts.isEmpty { continue }

        var feet = SIMD3<Float>(object.position.x, object.position.y, -object.position.z)
        if let ground = solid.floorHeight(feet.x, feet.z, below: feet.y + 80) { feet.y = ground }
        body.simdPosition = feet
        // In the level's own space a character looks down -Z.
        let facing = object.rotation * SIMD3<Float>(0, 0, -1)
        body.simdEulerAngles = SIMD3<Float>(0, atan2(facing.x, -facing.z), 0)

        let model = CharacterModel(body: body, parts: parts, bones: shared.bones, animation: animation,
                                   clips: shared.clips, skipped: 0)
        // Privates carry rifles; the military policeman doesn't.
        let isPrivate = man.name.hasPrefix("Soldier")
        let gun: SCNNode? = isPrivate ? rifle?.clone() : nil
        soldiers.append(Soldier(model, gun: gun, group: group))
        taken.insert(object.parent)
    }
    return soldiers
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


// MARK: - Level world
// GMS says where every object goes, PRM holds its triangles.

struct LevelBatchKey: Hashable {
    let texture: Int
    let flags: Int
    let alphaRef: Int
}

struct LevelBatch {
    var vertices: [Float] = []  // 9 per vertex: position, UV, colour
    var indices: [UInt32] = []
    var owners: [Int32] = []  // which mesh each triangle came from
}

struct SpawnPoint: Identifiable {
    let id: Int
    let name: String
    let position: SIMD3<Float>
}

// MARK: - Collision

// The level's triangles, sorted into a grid on the ground plane so only nearby ones get checked.
final class Solid {
    private struct Triangle {
        let a: SIMD3<Float>
        let b: SIMD3<Float>
        let c: SIMD3<Float>
        let isFloor: Bool  // flat enough to stand on
    }

    private var triangles: [Triangle] = []
    private var meshes = 0
    func nextMesh() -> Int {
        meshes += 1
        return meshes
    }
    private var cells: [Int: [Int32]] = [:]
    private let cellSize: Float = 200
    private(set) var lowest: Float = .greatestFiniteMagnitude

    private func cell(_ value: Float) -> Int { Int((value / cellSize).rounded(.down)) }
    private func key(_ x: Int, _ z: Int) -> Int { x &* 100_003 &+ z }

    func add(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
        let normal = simd_cross(b - a, c - a)
        let length = simd_length(normal)
        guard length > 0.001, length.isFinite else { return }
        let low = simd_min(simd_min(a, b), c)
        let high = simd_max(simd_max(a, b), c)
        guard abs(low.x) < 100_000, abs(high.x) < 100_000, abs(low.z) < 100_000, abs(high.z) < 100_000 else { return }
        let xs = cell(low.x)...cell(high.x)
        let zs = cell(low.z)...cell(high.z)
        guard xs.count * zs.count <= 400 else { return }  // backdrop pieces
        let number = Int32(triangles.count)
        triangles.append(Triangle(a: a, b: b, c: c, isFloor: abs(normal.y) / length > 0.7))
        lowest = min(lowest, low.y)
        for x in xs {
            for z in zs { cells[key(x, z), default: []].append(number) }
        }
    }

    private func forNearby(_ x: Float, _ z: Float, _ reach: Float, _ body: (Triangle) -> Void) {
        for cx in cell(x - reach)...cell(x + reach) {
            for cz in cell(z - reach)...cell(z + reach) {
                for number in cells[key(cx, cz)] ?? [] { body(triangles[Int(number)]) }
            }
        }
    }

    // Big floors about as high as the start, each as far as possible from the ones already picked.
    func spots(_ count: Int, near start: SIMD3<Float>) -> [SIMD3<Float>] {
        var candidates: [SIMD3<Float>] = []
        for t in triangles where t.isFloor {
            let area = simd_length(simd_cross(t.b - t.a, t.c - t.a)) / 2
            let middle = (t.a + t.b + t.c) / 3
            if area > 20_000, abs(middle.y - (start.y - 150)) < 400, simd_distance(middle, start) < 20_000 {
                candidates.append(middle + SIMD3<Float>(0, 160, 0))
            }
        }
        var picked: [SIMD3<Float>] = [start]
        while picked.count <= count {
            var best: SIMD3<Float>?
            var bestGap: Float = 800
            for c in candidates {
                var gap = Float.greatestFiniteMagnitude
                for p in picked { gap = min(gap, simd_distance(c, p)) }
                if gap > bestGap {
                    best = c
                    bestGap = gap
                }
            }
            guard let next = best else { break }
            picked.append(next)
        }
        return Array(picked.dropFirst())
    }

    // The highest floor under this spot that isn't above "top".
    func floorHeight(_ x: Float, _ z: Float, below top: Float) -> Float? {
        var best: Float?
        // Five points, so thin cracks between pieces don't swallow you.
        let points: [SIMD2<Float>] = [SIMD2(x, z), SIMD2(x + 15, z), SIMD2(x - 15, z), SIMD2(x, z + 15), SIMD2(x, z - 15)]
        forNearby(x, z, 15) { t in
            if !t.isFloor { return }
            let d = (t.b.z - t.c.z) * (t.a.x - t.c.x) + (t.c.x - t.b.x) * (t.a.z - t.c.z)
            if abs(d) < 0.000001 { return }
            for p in points {
                let u = ((t.b.z - t.c.z) * (p.x - t.c.x) + (t.c.x - t.b.x) * (p.y - t.c.z)) / d
                let v = ((t.c.z - t.a.z) * (p.x - t.c.x) + (t.a.x - t.c.x) * (p.y - t.c.z)) / d
                if u < -0.001 || v < -0.001 || u + v > 1.001 { continue }
                let y = u * t.a.y + v * t.b.y + (1 - u - v) * t.c.y
                if y <= top, y > (best ?? -Float.greatestFiniteMagnitude) { best = y }
            }
        }
        return best
    }

    // How far along the line from "start" to "end" you get before hitting something (0 to 1).
    func cast(_ start: SIMD3<Float>, _ end: SIMD3<Float>) -> (part: Float, normal: SIMD3<Float>) {
        let line = end - start
        let middle = (start + end) / 2
        var nearest: Float = 1
        var facing = SIMD3<Float>(0, 1, 0)
        forNearby(middle.x, middle.z, max(abs(line.x), abs(line.z)) / 2 + 1) { t in
            let ab = t.b - t.a, ac = t.c - t.a
            let p = simd_cross(line, ac)
            let d = simd_dot(ab, p)
            if abs(d) < 0.000001 { return }
            let s = start - t.a
            let u = simd_dot(s, p) / d
            if u < 0 || u > 1 { return }
            let q = simd_cross(s, ab)
            let v = simd_dot(line, q) / d
            if v < 0 || u + v > 1 { return }
            let hit = simd_dot(ac, q) / d
            if hit > 0, hit < nearest {
                nearest = hit
                facing = simd_normalize(simd_cross(ab, ac))
            }
        }
        return (nearest, facing)
    }

    func reach(_ start: SIMD3<Float>, _ end: SIMD3<Float>) -> Float {
        cast(start, end).part
    }

    // Where a bullet lands, checking a short stretch at a time so long shots stay fast.
    func shoot(from start: SIMD3<Float>, along direction: SIMD3<Float>) -> (point: SIMD3<Float>, normal: SIMD3<Float>)? {
        var from = start
        for _ in 0..<50 {
            let to = from + direction * 400
            let found = cast(from, to)
            if found.part < 1 { return (from + (to - from) * found.part, found.normal) }
            from = to
        }
        return nil
    }

    // Pushes a standing body sideways out of any wall it overlaps.
    func pushOut(_ start: SIMD3<Float>) -> SIMD3<Float> {
        var feet = start
        let radius: Float = 30
        forNearby(start.x, start.z, radius) { t in
            if t.isFloor { return }
            // Knee-high stays above stairs and kerbs; the other is the chest.
            for height: Float in [80, 135] {
                let p = feet + SIMD3<Float>(0, height, 0)
                let away = p - closestPoint(p, t.a, t.b, t.c)
                let distance = simd_length(away)
                if distance >= radius { continue }
                let flat = SIMD3<Float>(away.x, 0, away.z)
                let flatLength = simd_length(flat)
                if flatLength < 0.01 { continue }
                feet += flat / flatLength * (radius - distance)
            }
        }
        return feet
    }
}

func closestPoint(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> {
    let ab = b - a, ac = c - a, ap = p - a
    let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
    if d1 <= 0, d2 <= 0 { return a }
    let bp = p - b
    let d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
    if d3 >= 0, d4 <= d3 { return b }
    let vc: Float = d1 * d4 - d3 * d2
    if vc <= 0, d1 >= 0, d3 <= 0 { return a + ab * (d1 / (d1 - d3)) }
    let cp = p - c
    let d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
    if d6 >= 0, d5 <= d6 { return c }
    let vb: Float = d5 * d2 - d1 * d6
    if vb <= 0, d2 >= 0, d6 <= 0 { return a + ac * (d2 / (d2 - d6)) }
    let va: Float = d3 * d6 - d5 * d4
    if va <= 0, d4 - d3 >= 0, d5 - d6 >= 0 { return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6))) }
    let scale: Float = 1 / (va + vb + vc)
    return a + ab * (vb * scale) + ac * (vc * scale)
}

// The level's sound bank: names are listed in the .SND inside the ZIP, the .WHD beside
// the ZIP says where each sample is, and the .WAV beside it holds them (IMA ADPCM).
final class Sounds {
    private let engine = AVAudioEngine()
    private var players: [AVAudioPlayerNode] = []
    private var next = 0
    private var buffers: [String: AVAudioPCMBuffer] = [:]
    private var last: [String: CFTimeInterval] = [:]
    private let lock = NSLock()

    private static let wanted = [
        "GunAK2K_Shot", "GunAK2K_Reload", "GunBeretta_Shot_New1", "GunBeretta_Reload", "GunSPAS12_Shot",
        "GunPersuader_Chamber", "GunMagnum44_Shot", "GunMagnum_Reload", "Gun_Empty2", "Swing1", "Swing2",
        "Swing3", "Punch_Body_Weapon1", "Molotov_Throw1", "Molatov_Explode1", "Molatov_Explode2",
        "Molatov_Explode3", "Flame", "Road_Left_1", "Road_Left_2", "Road_Left_3", "Road_Right_1",
        "Road_Right_2", "Road_Right_3", "Flesh_1-DR1_85-4", "Flesh_3-DR1_85-11", "Male_Argh_Slim_1",
        "Male_Grunt_2a-large", "Male_Agony_4-large", "BodyFall_1", "BodyFall_3", "Selector_On", "Select_Item", "Scroll_Item",
        "Grenade_Land", "Exp2", "Exp3", "FirstAid_Use_02"]

    init?(level: URL) {
        let folder = level.deletingLastPathComponent()
        let base = level.deletingPathExtension().lastPathComponent.lowercased()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        func beside(_ kind: String) -> [UInt8]? {
            guard let url = files.first(where: { $0.lastPathComponent.lowercased() == base + kind }),
                  let data = try? Data(contentsOf: url) else { return nil }
            return [UInt8](data)
        }
        guard let whd = beside(".whd"), let wav = beside(".wav"),
              let snd = try? unzip(level, suffix: ".snd"),
              let format = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1) else { return nil }
        let index = Data(snd)
        for name in Sounds.wanted {
            buffers[name] = try? Sounds.load(name, index, snd, whd, wav, format)
        }
        // The wheel's ticks are very short and get lost on a phone speaker.
        for name in ["Selector_On", "Scroll_Item"] {
            guard let buffer = buffers[name], let out = buffer.floatChannelData?[0] else { continue }
            for i in 0..<Int(buffer.frameLength) { out[i] = max(-1, min(1, out[i] * 1.8)) }
        }
        if buffers.isEmpty { return nil }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        for _ in 0..<14 {
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            players.append(player)
        }
    }

    private static func load(_ name: String, _ index: Data, _ snd: [UInt8], _ whd: [UInt8], _ wav: [UInt8],
                             _ format: AVAudioFormat) throws -> AVAudioPCMBuffer? {
        var key: [UInt8] = [0]
        key += Array((name + ".wav").utf8)
        key.append(0)
        guard let found = index.range(of: Data(key)) else { return nil }
        // After the file name: two numbers, then the sample's place in the .WHD (plus one).
        let record = try snd.u32(found.upperBound + 8) - 1
        let kind = try whd.u32(record + 8)
        let rate = try whd.u32(record + 12)
        let length = try whd.u32(record + 24)
        let channels = try whd.u32(record + 28)
        let start = try whd.u32(record + 32)
        var count = try whd.u32(record + 36)
        let block = try whd.u32(record + 40)
        guard rate == 22050, channels == 1, kind == 1 || kind == 17 else { return nil }
        let data = try wav.bytes(start, length)
        let samples: [Int16]
        if kind == 17 {
            samples = decodeADPCM(data, block: block)
        } else {
            samples = stride(from: 0, to: data.count - 1, by: 2).map {
                Int16(bitPattern: UInt16(data[$0]) | UInt16(data[$0 + 1]) << 8)
            }
        }
        count = min(count, samples.count)
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let out = buffer.floatChannelData?[0] else { return nil }
        for i in 0..<count { out[i] = Float(samples[i]) / 32768 }
        buffer.frameLength = AVAudioFrameCount(count)
        return buffer
    }

    private static func decodeADPCM(_ data: [UInt8], block: Int) -> [Int16] {
        let steps: [Int] = [
            7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80,
            88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544,
            598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749,
            3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635,
            13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767]
        let moves: [Int] = [-1, -1, -1, -1, 2, 4, 6, 8]
        var out: [Int16] = []
        guard block > 4 else { return out }
        out.reserveCapacity(data.count * 2)
        var first = 0
        while first + 4 <= data.count {
            var value = Int(Int16(bitPattern: UInt16(data[first]) | UInt16(data[first + 1]) << 8))
            var index = min(88, Int(data[first + 2]))
            out.append(Int16(value))
            for i in (first + 4)..<min(first + block, data.count) {
                for shift in [0, 4] {
                    let code = Int(data[i] >> shift) & 15
                    let step = steps[index]
                    var change = step >> 3
                    if code & 4 != 0 { change += step }
                    if code & 2 != 0 { change += step >> 1 }
                    if code & 1 != 0 { change += step >> 2 }
                    if code & 8 != 0 { change = -change }
                    value = max(-32768, min(32767, value + change))
                    index = max(0, min(88, index + moves[code & 7]))
                    out.append(Int16(value))
                }
            }
            first += block
        }
        return out
    }

    func play(_ name: String, _ volume: Float = 1) {
        lock.lock()
        defer { lock.unlock() }
        // The Effects slider in the menu.
        let chosen = UserDefaults.standard.object(forKey: "effects") as? Double ?? 1
        let volume = volume * Float(chosen)
        guard volume > 0.02, let buffer = buffers[name] else { return }
        // Several pellets hitting at once should sound like one hit.
        let now = CACurrentMediaTime()
        if now - (last[name] ?? 0) < 0.05 { return }
        last[name] = now
        // A phone call or leaving the app stops the engine, so start it again when needed.
        if !engine.isRunning {
            players.forEach { $0.stop() }
            do { try engine.start() } catch { return }
        }
        let player = players[next]
        next = (next + 1) % players.count
        player.volume = volume
        player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        player.play()
    }
}

final class LevelWorld {
    let solid = Solid()
    let scene = SCNScene()
    let camera = SCNNode()
    var spawns: [SpawnPoint] = []
    var triangles = 0
    var hero: Hero?
    var soldiers: [Soldier] = []
    var sounds: Sounds?
}

struct Placed {
    let rotation: simd_float3x3
    let position: SIMD3<Float>
    let parent: Int
    let kind: Int
    let name: String
    let mesh: Int
    let hidden: Bool  // the game doesn't show this when the level starts
}

// The GMS object tree, with every transform already turned into world space.
func placeObjects(_ gms: [UInt8], _ names: [UInt8]) throws -> [Placed] {
    guard gms.count > 9, gms[8] == 0 else { throw GameError("Unknown scene file format.") }
    let plain = try (Data(gms[9...]) as NSData).decompressed(using: .zlib)
    let body = [UInt8](plain as Data)

    let table = try body.u32(0)
    let count = try body.u32(table)
    guard count <= body.count / 8 else { throw GameError("Bad scene file.") }
    var result: [Placed] = []
    var stack: [Int] = []
    var current = -1
    for i in 0..<count {
        let word = try body.u32(table + 4 + 8 * i)
        for _ in 0..<(word >> 25) {
            guard let up = stack.popLast() else { throw GameError("Bad scene tree.") }
            current = up
        }
        let record = (word << 2) & 0x03fffffc
        let m = try body.u32(record + 4)
        let p = try body.u32(record + 8)
        let c0 = try body.floats3(m + 24)
        let c1 = try body.floats3(m + 12)
        let c2 = try body.floats3(m)
        var rotation = simd_float3x3(c0, c1, c2)
        var position = try body.floats3(p)
        if current >= 0 {
            let parent = result[current]
            position = parent.rotation * position + parent.position
            rotation = parent.rotation * rotation
        }
        let nameOffset = try body.u32(record)
        let name = names.text(nameOffset, limit: 64)
        // HUD and map pieces, plus wrecked cars and buildings that sit inside the intact ones.
        // Everything under a hidden object is hidden too.
        let lower = name.lowercased()
        let wreck = lower.contains("exploding") && (lower.contains("car") || lower.hasSuffix("_run"))
        let parentHidden = current >= 0 && result[current].hidden
        let hidden = parentHidden || wreck || lower.contains("osd") || lower.hasPrefix("blast_mark")
        result.append(Placed(rotation: rotation, position: position, parent: current,
                             kind: try body.u32(record + 0x10),
                             name: name,
                             mesh: try body.u32(record + 0x0c) & 0x01ffffff,
                             hidden: hidden))
        if word & 0x01000000 != 0 {
            stack.append(current)
            current = i
        }
    }
    return result
}

// Adds one mesh entry to its batch. Returns false if it isn't a drawable static mesh.
@discardableResult
func addMesh(_ prm: [UInt8], _ entry: Int, _ object: Placed, _ textures: [Int: Texture],
             _ brightness: Float, _ batches: inout [LevelBatchKey: LevelBatch], _ solid: Solid) throws -> Bool {
    let slot = try prm.u32(entry + 0x04) & 0x7ff
    // Untextured meshes are helper boxes; crosshairs are HUD pieces.
    guard let texture = textures[slot], !texture.name.hasPrefix("Crosshair") else { return false }
    let vertexCount = try prm.u16(entry + 0x0e)
    let vertexStart = try prm.u32(entry + 0x14)
    let indexStart = try prm.u32(entry + 0x3c)
    let indexWords = try prm.u32(entry + 0x40)
    guard vertexCount > 0, indexWords > 0, vertexStart + 36 * vertexCount <= prm.count,
          indexStart + 2 * indexWords <= prm.count else { return false }

    let end = indexStart + 2 * indexWords
    var cursor = indexStart
    let strips = try prm.u16(cursor)
    cursor += 2
    var local: [UInt32] = []
    for _ in 0..<strips {
        let length = try prm.u16(cursor)
        cursor += 2
        guard cursor + 2 * length <= end else { return false }
        var strip: [Int] = []
        strip.reserveCapacity(length)
        for _ in 0..<length {
            let index = try prm.u16(cursor)
            guard index < vertexCount else { return false }
            strip.append(index)
            cursor += 2
        }
        for j in 0..<max(0, length - 2) {
            let a = strip[j], b = strip[j + 1], c = strip[j + 2]
            if a == b || b == c || a == c { continue }
            local.append(UInt32(j % 2 == 1 ? b : a))
            local.append(UInt32(j % 2 == 1 ? a : b))
            local.append(UInt32(c))
        }
    }
    if local.isEmpty { return false }

    let key = LevelBatchKey(texture: slot, flags: try prm.u32(entry + 0x20), alphaRef: try prm.u32(entry + 0x44))
    var batch = batches[key] ?? LevelBatch()
    batches[key] = nil  // so the arrays are grown in place, not copied
    let base = UInt32(batch.vertices.count / 9)
    // The game's vertex colours are its baked lighting.
    func light(_ byte: UInt8) -> Float { pow(Float(byte) / 255 * brightness, 2.2) }
    let blended = key.flags & 0x402607 != 0
    // Dirt, shadows, glows and rugs lie exactly on the floor or wall. Lift them a hair off it
    // along the surface direction, or the two flicker through each other.
    let lift: Float
    if key.flags & 0x40000 != 0 {
        lift = 0.8
    } else if object.name.lowercased().hasPrefix("rug") {
        lift = 0.5
    } else {
        lift = blended ? 0.3 : 0
    }
    for i in 0..<vertexCount {
        let o = vertexStart + 36 * i
        let local3 = try prm.floats3(o)
        let normal = try prm.floats3(o + 12)
        let world = object.rotation * (local3 + normal * lift) + object.position
        batch.vertices.append(world.x)
        batch.vertices.append(world.y)
        batch.vertices.append(-world.z)  // the game's Z points the other way
        batch.vertices.append(try prm.float(o + 28))
        batch.vertices.append(try prm.float(o + 32))
        batch.vertices.append(light(prm[o + 26]))  // stored as blue, green, red, alpha
        batch.vertices.append(light(prm[o + 25]))
        batch.vertices.append(light(prm[o + 24]))
        batch.vertices.append(blended ? Float(prm[o + 27]) / 255 : 1)
    }
    if simd_determinant(object.rotation) < 0 {
        for i in stride(from: 0, to: local.count, by: 3) { local.swapAt(i, i + 1) }
    }
    batch.indices.append(contentsOf: local.map { $0 + base })
    batch.owners.append(contentsOf: repeatElement(Int32(solid.nextMesh()), count: local.count / 3))
    // Shadows, glows and effects can be walked through; everything else is solid.
    let glow = blended && key.flags & 0x2 != 0 && key.flags & 0x400 == 0
    if key.flags & 0x62000 == 0, !glow {
        func corner(_ index: UInt32) -> SIMD3<Float> {
            let o = Int(index + base) * 9
            return SIMD3<Float>(batch.vertices[o], batch.vertices[o + 1], batch.vertices[o + 2])
        }
        for i in stride(from: 0, to: local.count, by: 3) {
            solid.add(corner(local[i]), corner(local[i + 1]), corner(local[i + 2]))
        }
    }
    batches[key] = batch
    return true
}

// Many levels put two surfaces in exactly the same place (patches, signs, trim). The phone
// can't tell which is in front, so they flicker. Find those and raise one a hair above the other.
struct Face {
    let key: LevelBatchKey
    let triangle: Int
    let owner: Int32
    let p: [SIMD3<Float>]
    let normal: SIMD3<Float>
}

struct PlaneCell: Hashable {
    let side: Int
    let band: Int
    let x: Int
    let y: Int
}

// Do two triangles in the same plane cover common ground? Touching edges don't count.
func trianglesOverlap(_ a: [SIMD2<Float>], _ b: [SIMD2<Float>]) -> Bool {
    for shape in [a, b] {
        for i in 0..<3 {
            let edge = shape[(i + 1) % 3] - shape[i]
            let length = simd_length(edge)
            if length < 0.000001 { continue }
            let axis = SIMD2<Float>(edge.y, -edge.x) / length
            let pa = a.map { simd_dot($0, axis) }
            let pb = b.map { simd_dot($0, axis) }
            if min(pa.max()!, pb.max()!) - max(pa.min()!, pb.min()!) < 1 { return false }
        }
    }
    return true
}

func separateOverlaps(_ batches: inout [LevelBatchKey: LevelBatch]) {
    var faces: [Face] = []
    var meshArea: [Int32: Float] = [:]
    for (key, batch) in batches {
        for t in 0..<(batch.indices.count / 3) {
            let p: [SIMD3<Float>] = (0..<3).map { corner in
                let o = Int(batch.indices[3 * t + corner]) * 9
                return SIMD3<Float>(batch.vertices[o], batch.vertices[o + 1], batch.vertices[o + 2])
            }
            let cross = simd_cross(p[1] - p[0], p[2] - p[0])
            let length = simd_length(cross)
            guard length > 1, length.isFinite, p.allSatisfy({ simd_reduce_max(simd_abs($0)) < 100_000 }) else { continue }
            let owner = batch.owners[t]
            meshArea[owner, default: 0] += length / 2
            faces.append(Face(key: key, triangle: t, owner: owner, p: p, normal: cross / length))
        }
    }
    // Solid surfaces go underneath see-through ones, and big pieces underneath small ones.
    faces.sort { a, b in
        let seeA = a.key.flags & 0x402607 != 0, seeB = b.key.flags & 0x402607 != 0
        if seeA != seeB { return seeB }
        let areaA = meshArea[a.owner] ?? 0, areaB = meshArea[b.owner] ?? 0
        if areaA != areaB { return areaA > areaB }
        if a.owner != b.owner { return a.owner < b.owner }
        return a.triangle < b.triangle
    }

    var cells: [PlaneCell: [Int32]] = [:]
    var levels = [Int](repeating: 0, count: faces.count)
    for (number, face) in faces.enumerated() {
        let n = face.normal
        let size = simd_abs(n)
        let axis = size.x >= size.y && size.x >= size.z ? 0 : (size.y >= size.z ? 1 : 2)
        let u = axis == 0 ? 1 : 0
        let v = axis == 2 ? 1 : 2
        func flat(_ p: [SIMD3<Float>]) -> [SIMD2<Float>] { p.map { SIMD2<Float>($0[u], $0[v]) } }
        let mine = flat(face.p)
        let band = Int((simd_dot(n, face.p[0]) / 4).rounded())
        let side = axis * 2 + (n[axis] > 0 ? 1 : 0)
        let x0 = Int((min(mine[0].x, mine[1].x, mine[2].x) / 200).rounded(.down))
        let x1 = Int((max(mine[0].x, mine[1].x, mine[2].x) / 200).rounded(.down))
        let y0 = Int((min(mine[0].y, mine[1].y, mine[2].y) / 200).rounded(.down))
        let y1 = Int((max(mine[0].y, mine[1].y, mine[2].y) / 200).rounded(.down))
        if (x1 - x0 + 1) * (y1 - y0 + 1) > 400 { continue }  // backdrop pieces

        var level = 0
        for x in x0...x1 {
            for y in y0...y1 {
                for near in (band - 1)...(band + 1) {
                    for index in cells[PlaneCell(side: side, band: near, x: x, y: y)] ?? [] {
                        let j = Int(index)
                        if levels[j] < level { continue }
                        let other = faces[j]
                        if simd_dot(n, other.normal) < 0.999 { continue }
                        if face.p.contains(where: { abs(simd_dot(other.normal, $0 - other.p[0])) > 0.6 }) { continue }
                        if trianglesOverlap(mine, flat(other.p)) { level = min(6, levels[j] + 1) }
                    }
                }
            }
        }
        for x in x0...x1 {
            for y in y0...y1 {
                cells[PlaneCell(side: side, band: band, x: x, y: y), default: []].append(Int32(number))
            }
        }
        levels[number] = level
    }

    for (number, face) in faces.enumerated() where levels[number] > 0 {
        guard var batch = batches[face.key] else { continue }
        batches[face.key] = nil  // so the arrays are changed in place, not copied
        let raise = face.normal * (0.6 * Float(levels[number]))
        for corner in 0..<3 {
            // A raised triangle gets its own copy of each corner.
            let slot = 3 * face.triangle + corner
            let o = Int(batch.indices[slot]) * 9
            var vertex = Array(batch.vertices[o..<(o + 9)])
            vertex[0] += raise.x
            vertex[1] += raise.y
            vertex[2] += raise.z
            batch.indices[slot] = UInt32(batch.vertices.count / 9)
            batch.vertices.append(contentsOf: vertex)
        }
        batches[face.key] = batch
    }
}

func levelMaterial(_ key: LevelBatchKey, _ tex: [UInt8], _ texture: Texture) throws -> SCNMaterial {
    let flags = key.flags
    let blended = flags & 0x402607 != 0
    let material = SCNMaterial()
    material.lightingModel = .constant
    material.isDoubleSided = flags & 0x80000 != 0
    material.diffuse.contents = try decodeTexture(tex, texture, keepAlpha: blended)
    material.diffuse.wrapS = flags & 0x4000 != 0 ? .clamp : .repeat
    material.diffuse.wrapT = flags & 0x8000 != 0 ? .clamp : .repeat
    material.diffuse.mipFilter = .linear
    if blended {
        if flags & 0x2000 != 0 {
            material.blendMode = .multiply  // shadows
        } else if flags & 0x2 != 0, flags & 0x400 == 0 {
            material.blendMode = .add  // glows
        } else {
            material.blendMode = .alpha
        }
        if material.blendMode == .alpha {
            // Fully see-through pixels must not block whatever is behind them.
            let cut = key.alphaRef > 0 && key.alphaRef < 256 ? Float(key.alphaRef) / 255 : 0.01
            material.shaderModifiers = [.fragment: "if (_output.color.a < \(cut)) { discard_fragment(); }"]
        }
    }
    if flags & 0x40000 != 0 { material.writesToDepthBuffer = false }
    return material
}

func levelNode(_ batch: LevelBatch, _ material: SCNMaterial) -> SCNNode {
    let data = batch.vertices.withUnsafeBufferPointer { Data(buffer: $0) }
    let count = batch.vertices.count / 9
    func source(_ kind: SCNGeometrySource.Semantic, _ parts: Int, _ offset: Int) -> SCNGeometrySource {
        SCNGeometrySource(data: data, semantic: kind, vectorCount: count, usesFloatComponents: true,
                          componentsPerVector: parts, bytesPerComponent: 4, dataOffset: offset * 4, dataStride: 36)
    }
    let element = SCNGeometryElement(data: batch.indices.withUnsafeBufferPointer { Data(buffer: $0) },
                                     primitiveType: .triangles, primitiveCount: batch.indices.count / 3,
                                     bytesPerIndex: 4)
    let shape = SCNGeometry(sources: [source(.vertex, 3, 0), source(.texcoord, 2, 3), source(.color, 4, 5)],
                            elements: [element])
    shape.materials = [material]
    return SCNNode(geometry: shape)
}

// The weapon pictures from the game's own screen, found among the level's textures.
func weaponPictures(_ tex: [UInt8], _ textures: [Int: Texture]) -> [String: UIImage] {
    let names = ["Pistol": "BERETTA_on", "AK": "AK_on", "Shotgun": "SPAS12_on", "Revolver": "Magnum44_on",
                 "Wrench": "WRENCH_on", "Molotov": "MOLOTOW_on", "Grenade": "FRAGGRENADE_on",
                 "Hands": "NONE_on", "Medkit": "HealthL_on"]
    var pictures: [String: UIImage] = [:]
    for (gun, name) in names {
        guard let texture = textures.values.first(where: { $0.name == name }),
              let image = try? decodeTexture(tex, texture, keepAlpha: true) else { continue }
        // The drawing sits left of centre; cut the same window out of each so sizes stay true.
        let window = CGRect(x: 4, y: 3, width: 92, height: 56)
        pictures[gun] = UIImage(cgImage: image.cropping(to: window) ?? image)
    }
    return pictures
}

// The game's crosshairs. It adds them to the screen, so their brightness becomes our opacity.
func crosshairPictures(_ tex: [UInt8], _ textures: [Int: Texture]) -> [String: UIImage] {
    let names = ["Pistol": "Crosshair_Add_Gun_01a", "Revolver": "Crosshair_Add_Gun_01a",
                 "AK": "Crosshair_Add_Rifle_01a", "Shotgun": "Crosshair_Add_shotGun_01a",
                 "Molotov": "Crosshair_Add_Grenade_01a", "Grenade": "Crosshair_Add_Grenade_01a"]
    var pictures: [String: UIImage] = [:]
    for (gun, name) in names {
        guard let texture = textures.values.first(where: { $0.name == name }),
              let image = try? decodeTexture(tex, texture, keepAlpha: true) else { continue }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let white: CGImage? = pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            for i in stride(from: 0, to: buffer.count, by: 4) {
                let light = UInt8(min(255, Int(max(buffer[i], buffer[i + 1], buffer[i + 2])) * 2))
                for c in 0..<4 { buffer[i + c] = light }
            }
            return context.makeImage()
        }
        if let white = white { pictures[gun] = UIImage(cgImage: white).withRenderingMode(.alwaysTemplate) }
    }
    // The wrench aim from the PC game: a see-through dot with a lighter ring.
    let dot = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { context in
        let circle = CGRect(x: 7, y: 7, width: 16, height: 16)
        context.cgContext.setFillColor(UIColor(white: 1, alpha: 0.28).cgColor)
        context.cgContext.fillEllipse(in: circle)
        context.cgContext.setStrokeColor(UIColor(white: 1, alpha: 0.3).cgColor)
        context.cgContext.setLineWidth(1.5)
        context.cgContext.strokeEllipse(in: circle.insetBy(dx: 0.75, dy: 0.75))
    }
    pictures["Wrench"] = dot.withRenderingMode(.alwaysTemplate)
    return pictures
}

func buildWorld(_ url: URL, brightness: Float) throws -> LevelWorld {
    let gms = try unzip(url, suffix: ".gms")
    let names = try unzip(url, suffix: ".buf")
    let prm = try unzip(url, suffix: ".prm")
    let tex = try unzip(url, suffix: ".tex")
    var textures: [Int: Texture] = [:]
    for texture in try listTextures(tex) { textures[texture.id] = texture }

    let objects = try placeObjects(gms, names)
    // Object kinds that are scenery. The rest are triggers, particles, menus and so on.
    let visible: Set<Int> = [0x200002, 0x200015, 0x2007f9, 0x2003e8]
    var batches: [LevelBatchKey: LevelBatch] = [:]
    let world = LevelWorld()

    for (number, object) in objects.enumerated() {
        // Where the hero stands when the mission starts, plus any checkpoints.
        let isHero = object.name == "Hero" && object.kind == 0x100001 && !object.hidden
        if isHero || object.name == "HeroStartPos", simd_length(object.position) > 1 {
            var area = object.parent >= 0 ? objects[object.parent].name : "Start"
            if isHero { area = "Mission start" }
            world.spawns.append(SpawnPoint(id: number, name: area,
                position: SIMD3<Float>(object.position.x, object.position.y + 150, -object.position.z)))
        }
        guard visible.contains(object.kind), !object.hidden, !object.name.lowercased().contains("burnout") else { continue }
        var entry = object.mesh
        var seen = Set<Int>()
        while entry > 0, entry + 0x7c <= prm.count, seen.insert(entry).inserted {
            // 0x10100 is a skinned character; those need their skeleton.
            if try prm.u32(entry) != 0x00010100 {
                try addMesh(prm, entry, object, textures, brightness, &batches, world.solid)
            }
            entry = try prm.u32(entry + 0x08) & 0x01ffffff
        }
    }

    separateOverlaps(&batches)

    for (key, batch) in batches {
        guard let texture = textures[key.texture], let material = try? levelMaterial(key, tex, texture) else { continue }
        world.triangles += batch.indices.count / 3
        world.scene.rootNode.addChildNode(levelNode(batch, material))
    }
    if world.triangles == 0 { throw GameError("Nothing to draw in this level.") }

    world.spawns.sort { a, b in
        if (a.name == "Mission start") != (b.name == "Mission start") { return a.name == "Mission start" }
        return a.name < b.name
    }
    if world.spawns.isEmpty { world.spawns = [SpawnPoint(id: -1, name: "Start", position: SIMD3<Float>(0, 200, 0))] }
    // Some levels mark no checkpoints, so pick spread-out places with a floor.
    if world.spawns.count < 2 {
        let start = world.spawns[0].position
        for (i, spot) in world.solid.spots(8, near: start).enumerated() {
            world.spawns.append(SpawnPoint(id: -2 - i, name: "Spot \(i + 1)", position: spot))
        }
    }

    world.sounds = Sounds(level: url)
    let camera = SCNCamera()
    camera.automaticallyAdjustsZRange = false
    camera.zNear = 15
    camera.zFar = 200000
    camera.fieldOfView = 65
    // Chris is optional: a level without him still loads.
    if let anm = try? unzip(url, suffix: ".anm"),
       let hero = try? buildHero(prm, anm, tex, textures, objects) {
        hero.icons = weaponPictures(tex, textures)
        hero.sights = crosshairPictures(tex, textures)
        if let texture = textures.values.first(where: { $0.name == "FF_Particle_Fire_01a" }),
           let image = try? decodeTexture(tex, texture, keepAlpha: true) {
            hero.fireImage = UIImage(cgImage: image)
        }
        world.hero = hero
        hero.node.isHidden = true
        world.scene.rootNode.addChildNode(hero.node)
    }
    if let anm = try? unzip(url, suffix: ".anm"),
       let soldiers = try? buildSoldiers(prm, anm, tex, textures, objects, world.solid) {
        world.soldiers = soldiers
        // A shortcut in Teleport to each bunch of them.
        var listed = Set<String>()
        for (i, soldier) in soldiers.enumerated() {
            world.scene.rootNode.addChildNode(soldier.node)
            if listed.insert(soldier.group).inserted {
                let at = soldier.node.simdPosition
                let ahead = soldier.node.simdOrientation.act(SIMD3<Float>(0, 0, 1))
                let head = at + SIMD3<Float>(0, 120, 0)
                let open = max(0, world.solid.reach(head, head + ahead * 450) * 450 - 60)
                world.spawns.append(SpawnPoint(id: 1_000_000 + i, name: "Soldiers: \(soldier.group)",
                                               position: head + ahead * open + SIMD3<Float>(0, 60, 0)))
            }
        }
    }
    world.camera.camera = camera
    world.scene.rootNode.addChildNode(world.camera)
    world.scene.background.contents = UIColor(red: 0.65, green: 0.82, blue: 0.91, alpha: 1)
    return world
}

// MARK: - Walking around

// Moves the player every frame. SceneKit calls this from its own render thread.
// What the on-screen controls need to know.
struct Hud: Equatable {
    var armed = false
    var held = -1
    var rounds = 0
    var spare = 0
    var aiming = false
    var title = ""  // the ammo count under the weapon picture
    var hit = false
    var power: Float = -1  // the throw bar, -1 when not winding up
    var health = 100
    var pain: Float = 0  // strength of the red flash, 0 to 1
    var dead = false
    var lives = 0  // goes up each time you come back
    var item = false  // holding something that isn't a weapon
}

final class Pilot: NSObject, SCNSceneRendererDelegate {
    var solid: Solid?
    var hero: Hero?
    var thirdPerson = true
    var flying = false
    var flySpeed: Float = 600
    var walkSpeed: Float = 400
    var yaw: Float = 0
    var pitch: Float = 0
    var move = CGPoint.zero  // the on-screen joystick
    var jumpPressed = false
    var sneakPressed = false
    var sneakChanged: ((Bool) -> Void)?
    var gunPressed = false
    var picked: Int?  // chosen on the weapon wheel
    var wheelByPad: ((Bool, CGFloat, CGFloat) -> Void)?
    private var padGun = false
    private var padGunTime: Float = 0  // how long Y has been down
    private var padWheelOpen = false
    private var padTrigger = false
    var aimToggled = false
    var fireHeld = false
    var fireTapped = false
    var reloadPressed = false
    var lookScale: Float = 1  // slower turning while aiming
    var marks: SCNNode?
    var sounds: Sounds?
    private var walked: Float = 0  // ground covered since the last footstep
    private var leftFoot = false
    private var crackle: Float = 0  // time until the fire sound repeats
    private static let shotSounds = ["Pistol": "GunBeretta_Shot_New1", "AK": "GunAK2K_Shot",
                                     "Shotgun": "GunSPAS12_Shot", "Revolver": "GunMagnum44_Shot"]
    private static let reloadSounds = ["Pistol": "GunBeretta_Reload", "AK": "GunAK2K_Reload",
                                       "Shotgun": "GunPersuader_Chamber", "Revolver": "GunMagnum_Reload"]
    private var action: Float = 0  // seconds left of a swing or throw
    private var actionLength: Float = 1
    private var struck = false  // the swing has landed, or the bottle has left
    private var charge: Float?  // seconds Fire has been held to wind up a throw
    private var power: Float = 0  // how hard the current throw is, 0 to 1
    private var bottles: [(node: SCNNode, speed: SIMD3<Float>, age: Float)] = []
    private var fires: [(node: SCNNode, place: SIMD3<Float>, left: Float, tick: Float, damage: Int)] = []
    private var grenades: [(node: SCNNode, speed: SIMD3<Float>, fuse: Float, puff: Float, damage: Int)] = []
    private var trail: Float = 0  // time until a flying bottle drops its next bit of fire
    private let smokeShape = dotPlane(30, dotImage(UIColor(white: 0.6, alpha: 0.6), UIColor(white: 0.5, alpha: 0)))
    var soldiers: [Soldier] = []
    var difficulty = 2
    private var health = 100
    private var pain: Float = 0
    private var painQuiet: Float = 0  // time until he can cry out again
    private var deadFor: Float = -1  // seconds since you died, -1 while alive
    private var lives = 0
    private var grace: Float = 4  // nobody shoots for a moment after you arrive
    private var arrived = SIMD3<Float>(0, 0, 0)  // where to come back to
    private var lastWeapon = -1  // what to pick up again after a medkit
    private var hitLeft: Float = 0  // how long the crosshair stays red
    var hudChanged: ((Hud) -> Void)?
    private var hud = Hud()
    private var cooldown: Float = 0
    private var reloading: Float = 0  // seconds left
    private var reloadLength: Float = 1
    private var armsUp: Float = 0  // keeps the gun raised just after a shot
    private var flashLeft: Float = 0
    private var zoom: Float = 0
    private let flameShape: SCNPlane = {
        let plane = dotPlane(70, dotImage(UIColor(red: 1, green: 0.75, blue: 0.2, alpha: 0.9),
                                          UIColor(red: 0.9, green: 0.2, blue: 0, alpha: 0)))
        plane.firstMaterial?.blendMode = .add
        return plane
    }()
    private let markShape = dotPlane(7, dotImage(UIColor(white: 0.03, alpha: 0.95), UIColor(white: 0.1, alpha: 0)))
    private var sneaking = false
    private var jumping = false
    private var height: Float = 160  // camera height above the feet
    private var padJump = false  // controller buttons, as they were last frame
    private var padSneak = false
    private let eye: Float = 160
    private var lastTime: TimeInterval = 0
    private var feet = SIMD3<Float>(0, 0, 0)
    private var safe: SIMD3<Float>?  // the last place you stood
    private var shown: SIMD3<Float>?  // where the camera was left last frame
    private var fall: Float = 0
    private var grounded = false
    private var smoothY: Float = 0  // eased height, so stairs don't jolt the view
    private var heading: Float = 0  // which way Chris faces

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let step = lastTime == 0 ? 0 : Float(min(0.05, time - lastTime))
        lastTime = time
        guard let camera = renderer.pointOfView else { return }

        // A game controller works alongside the touch controls.
        var stick = move
        var padAim = false
        var padFire = false
        if let pad = GCController.current?.extendedGamepad {
            let x = pad.leftThumbstick.xAxis.value, y = pad.leftThumbstick.yAxis.value
            if hypot(x, y) > 0.15 { stick = CGPoint(x: CGFloat(x), y: CGFloat(-y)) }
            let lookX = pad.rightThumbstick.xAxis.value, lookY = pad.rightThumbstick.yAxis.value
            // With the wheel open the right stick picks a weapon instead of looking.
            if !padWheelOpen {
                if abs(lookX) > 0.15 { yaw -= lookX * 2.8 * step }
                if abs(lookY) > 0.15 { pitch = max(-1.5, min(1.5, pitch + lookY * 2.0 * step)) }
            }
            if pad.buttonA.isPressed, !padJump { jumpPressed = true }
            if pad.buttonB.isPressed, !padSneak { sneakPressed = true }
            padJump = pad.buttonA.isPressed
            padSneak = pad.buttonB.isPressed
            // Tap Y for the next weapon, hold it for the wheel.
            let gunDown = pad.buttonY.isPressed && !flying
            if gunDown {
                padGunTime += step
                if padGunTime > 0.25 {
                    padWheelOpen = true
                    let tell = wheelByPad
                    let x = CGFloat(lookX), y = CGFloat(-lookY)
                    DispatchQueue.main.async { tell?(true, x, y) }
                }
            } else if padGun {
                if padWheelOpen {
                    padWheelOpen = false
                    let tell = wheelByPad
                    DispatchQueue.main.async { tell?(false, 0, 0) }
                } else if !flying {
                    gunPressed = true
                }
                padGunTime = 0
            }
            padGun = gunDown
            padAim = pad.leftTrigger.isPressed
            padFire = pad.rightTrigger.isPressed
            if padFire, !padTrigger { fireTapped = true }
            padTrigger = padFire
            if pad.buttonX.isPressed { reloadPressed = true }
        }
        if deadFor >= 0 {
            // Nothing you press counts while you're down.
            stick = .zero
            jumpPressed = false
            sneakPressed = false
            gunPressed = false
            picked = nil
            fireTapped = false
            fireHeld = false
            reloadPressed = false
            padFire = false
            aimToggled = false
            padAim = false
        }
        if gunPressed {
            gunPressed = false
            reloading = 0
            armsUp = 0
            action = 0
            charge = nil
            hero?.nextGun()
            sounds?.play("Select_Item", 0.6)
            if hero?.gun == nil { aimToggled = false }
        }
        if let pick = picked {
            picked = nil
            // Picking what you already hold leaves a reload running.
            if let hero = hero, pick != hero.heldIndex {
                reloading = 0
                armsUp = 0
                action = 0
                charge = nil
                hero.select(pick)
                sounds?.play("Select_Item", 0.6)
                if hero.gun == nil { aimToggled = false }
            }
        }
        if sneakPressed {
            sneakPressed = false
            setSneaking(!sneaking)
        }
        let wantsJump = jumpPressed
        jumpPressed = false

        // Shooting
        let gun = flying || deadFor >= 0 ? nil : hero?.gun
        let aiming = gun != nil && gun?.kind != .melee && gun?.kind != .item && (aimToggled || padAim)
        if let hero = hero, hero.gun?.kind != .item { lastWeapon = hero.heldIndex }
        cooldown = max(0, cooldown - step)
        armsUp = max(0, armsUp - step)
        flashLeft = max(0, flashLeft - step)
        hitLeft = max(0, hitLeft - step)
        for soldier in soldiers {
            soldier.update(step, far: simd_distance(soldier.node.simdPosition, camera.simdPosition))
        }
        var shot = false
        var swung = false
        var thrown = false
        if let gun = gun, let hero = hero {
            let pulled = fireTapped || (gun.automatic && (fireHeld || padFire))
            // Firing stops a shell-by-shell reload.
            if gun.oneByOne, fireTapped, hero.loaded > 0 { reloading = 0 }
            if gun.kind == .item {
                if action > 0 {
                    action = max(0, action - step)
                    if !struck, action <= actionLength * 0.4, hero.loaded > 0 {
                        struck = true
                        hero.loaded -= 1
                        health = 100
                        pain = 0
                    }
                    // Done: back to what you had before.
                    if action == 0 {
                        hero.select(lastWeapon)
                        sounds?.play("Select_Item", 0.6)
                    }
                } else if fireTapped, cooldown == 0, hero.loaded > 0, health < 100 {
                    actionLength = 0.5
                    action = actionLength
                    struck = false
                    fireTapped = false
                    cooldown = gun.delay
                    sounds?.play("FirstAid_Use_02")
                }
                if hero.gun?.kind == .item { hero.showHeld(hero.loaded > 0) }
            } else if !gun.shoots {
                if action > 0 {
                    action = max(0, action - step)
                    // A swing connects about a third in; a throw leaves the hand near the end of the jump.
                    let lands = actionLength * (gun.kind == .melee ? 0.65 : 0.12)
                    if !struck, action <= lands, gun.kind == .melee || hero.loaded > 0 {
                        struck = true
                        if gun.kind == .melee {
                            swung = true
                        } else {
                            hero.loaded -= 1
                            thrown = true
                        }
                    }
                } else if gun.kind == .melee {
                    if pulled, cooldown == 0 {
                        actionLength = 0.5  // the swing is 12 frames at 25 a second
                        action = actionLength
                        struck = false
                        fireTapped = false  // one tap, one swing
                        cooldown = gun.delay
                        armsUp = gun.delay
                        sounds?.play("Swing\(Int.random(in: 1...3))", 0.8)
                    }
                } else if let held = charge {
                    // Keep facing where you look while winding up.
                    armsUp = 0.3
                    if fireHeld || padFire {
                        charge = held + step
                    } else {
                        charge = nil
                        power = min(1, held)  // one second is a full-strength throw
                        actionLength = 0.52
                        action = actionLength
                        struck = false
                        cooldown = gun.delay
                        armsUp = gun.delay
                        sounds?.play("Molotov_Throw1", 0.8)
                    }
                } else if fireTapped, cooldown == 0, hero.loaded > 0 {
                    charge = 0
                    fireTapped = false  // a quick tap is a short throw
                    armsUp = 0.3
                }
                // The next bottle only shows once the throw is over.
                if gun.kind == .thrown { hero.showHeld(hero.loaded > 0 && !(struck && action > 0)) }
            } else if reloading > 0 {
                reloading -= step
                if reloading <= 0 {
                    reloading = 0
                    let take = min(gun.oneByOne ? 1 : gun.magazine - hero.loaded, hero.spare)
                    hero.loaded += take
                    hero.spare -= take
                    if gun.oneByOne, hero.loaded < gun.magazine, hero.spare > 0 { startReload() }
                }
            } else if reloadPressed, hero.loaded < gun.magazine, hero.spare > 0 {
                startReload()
            } else if pulled, cooldown == 0 {
                if hero.loaded == 0 {
                    if hero.spare > 0 {
                        startReload()
                    } else if fireTapped {
                        sounds?.play("Gun_Empty2")
                    }
                } else {
                    hero.loaded -= 1
                    cooldown = gun.delay
                    armsUp = 0.8
                    flashLeft = 0.05
                    shot = true
                    sounds?.play(Pilot.shotSounds[gun.name] ?? "", 0.8)
                }
            }
        }
        if gun == nil { charge = nil }
        burn(step)
        fly(step)
        if shot { alarm() }
        // A tap during the short gap between shots still counts.
        if gun == nil || cooldown == 0 || shot { fireTapped = false }
        reloadPressed = false
        let engaged = gun != nil && (aiming || armsUp > 0)
        zoom += ((aiming ? 1 : 0) - zoom) * min(1, step * 10)
        lookScale = 1 - 0.4 * zoom
        camera.camera?.fieldOfView = CGFloat(65 - 20 * zoom)
        hero?.flash(flashLeft > 0)

        camera.eulerAngles = SCNVector3(pitch, yaw, 0)
        let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
        let look = SIMD3<Float>(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))

        // Something else moved the camera (start or Teleport), so begin from there.
        if shown == nil || simd_distance(shown!, camera.simdPosition) > 1 {
            feet = camera.simdPosition - SIMD3<Float>(0, eye, 0)
            safe = nil
            fall = 0
            grounded = false
            jumping = false
            smoothY = feet.y
            heading = yaw + Float.pi
            arrived = camera.simdPosition
            calm()
        }

        if flying || solid == nil {
            let push: SIMD3<Float> = right * Float(stick.x) - look * Float(stick.y)
            camera.simdPosition += push * (flySpeed * step)
            feet = camera.simdPosition - SIMD3<Float>(0, eye, 0)
            fall = 0
            grounded = false
            jumping = false
            smoothY = feet.y
            hero?.node.isHidden = true
        } else if let solid = solid {
            if wantsJump, grounded {
                setSneaking(false)  // jumping stands you up
                fall = 650
                grounded = false
                jumping = true
            }
            // A light push on the stick walks, a full push runs.
            let push = min(1, Float(hypot(stick.x, stick.y)))
            var speed: Float = 0
            if push > 0.85 {
                speed = sneaking ? 240 : walkSpeed
            } else if push > 0.1 {
                speed = sneaking ? 110 : 160
            }
            if engaged { speed = min(speed, sneaking ? 110 : 160) }
            let forward = SIMD3<Float>(-sin(yaw), 0, -cos(yaw))
            var direction = SIMD3<Float>(0, 0, 0)
            if speed > 0 {
                direction = simd_normalize(right * Float(stick.x) - forward * Float(stick.y))
            }
            let before = feet
            walk(solid, direction * speed, step)
            footsteps(hypot(feet.x - before.x, feet.z - before.z), speed)
            if grounded { jumping = false }
            height += ((sneaking ? 115 : eye) - height) * min(1, step * 10)

            smoothY = abs(feet.y - smoothY) > 60 ? feet.y : smoothY + (feet.y - smoothY) * min(1, step * 15)
            let head = SIMD3<Float>(feet.x, smoothY + height, feet.z)
            var place = head
            var seeHero = false
            if thirdPerson, let hero = hero {
                // Behind him and over the right shoulder, pulled in if a wall is in the way.
                // Aiming brings it right up behind his head, as framed in the PC game.
                let up = simd_cross(right, look)
                let side: SIMD3<Float> = right * (35 - 13 * zoom)
                let lift: SIMD3<Float> = up * (10 * zoom)
                let back: SIMD3<Float> = look * (260 - 211 * zoom)
                let wanted = head + side + lift - back
                let length = simd_distance(head, wanted)
                let part = solid.reach(head, wanted)
                var open = part * length - 20
                if part >= 1 { open += 20 * zoom }  // nothing behind: go all the way
                open = max(0, open)
                place = head + (wanted - head) * (open / length)
                seeHero = open > 70 - 45 * zoom

                // With the gun up he faces where you look; otherwise where he's going.
                if engaged {
                    let turn = yaw + Float.pi - heading
                    heading += atan2(sin(turn), cos(turn)) * min(1, step * 20)
                } else if speed > 0 {
                    let turn = atan2(direction.x, direction.z) - heading
                    heading += atan2(sin(turn), cos(turn)) * min(1, step * 12)
                }
                hero.node.simdPosition = SIMD3<Float>(feet.x, smoothY, feet.z)
                hero.node.simdEulerAngles = SIMD3<Float>(0, heading, 0)

                var motion = Hero.Motion.stand
                var rate: Float = 1
                if deadFor >= 0 { seeHero = true }
                if !grounded && fall < -500 {
                    motion = .fall
                } else if jumping {
                    motion = .jump
                    rate = 1.6
                } else if engaged && speed > 0 {
                    // Strafing and backing away while the gun stays forward.
                    let along = simd_dot(direction, forward)
                    let side = simd_dot(direction, right)
                    if abs(along) >= abs(side) {
                        if sneaking {
                            motion = along > 0 ? .sneakWalk : .sneakBack
                        } else {
                            motion = along > 0 ? .walk : .back
                        }
                    } else if sneaking {
                        motion = .sneakWalk
                    } else {
                        motion = side > 0 ? .right : .left
                        rate = 0.5
                    }
                } else if sneaking {
                    motion = speed > 110 ? .sneakRun : (speed > 0 ? .sneakWalk : .sneak)
                } else if speed > 160 {
                    motion = .run
                    rate = speed / 400
                } else if speed > 0 {
                    motion = .walk
                }
                let progress: Float? = reloading > 0 ? 1 - reloading / reloadLength : nil
                let swing: Float? = action > 0 ? 1 - action / actionLength : nil
                if deadFor >= 0 {
                    hero.die(deadFor / 3)  // the clip is about 3 seconds long
                } else {
                    hero.animate(motion, step, speed: rate, aim: engaged ? pitch : nil, reload: progress,
                                 action: swing, windup: charge)
                }
            }
            hero?.node.isHidden = !seeHero
            camera.simdPosition = place

            if shot, let gun = gun {
                // Start level with Chris, so things behind him don't catch the bullet.
                let start = place + look * simd_distance(place, head)
                let spread: Float = gun.pellets > 1 ? 0.055 : 0
                for _ in 0..<gun.pellets {
                    let off = SIMD3<Float>(Float.random(in: -spread...spread), Float.random(in: -spread...spread),
                                           Float.random(in: -spread...spread))
                    fire(solid, start, simd_normalize(look + off), damage: gun.damage)
                }
            }
            if swung, let gun = gun { swing(solid, damage: gun.damage) }
            if thrown, let gun = gun {
                if gun.name == "Grenade" {
                    throwGrenade(look, held: gun)
                } else {
                    throwBottle(look, held: gun)
                }
            }
        }
        shown = camera.simdPosition
        if !flying, let solid = solid { fight(solid, step, moving: hypot(stick.x, stick.y) > 0.5) }
        pain = max(0, pain - step * 1.4)
        painQuiet = max(0, painQuiet - step)
        if deadFor >= 0 {
            deadFor += step
            if deadFor > 4 {
                // Back to where you arrived, with everything refilled.
                deadFor = -1
                health = 100
                pain = 0
                lives += 1
                reloading = 0
                action = 0
                charge = nil
                hero?.restock()
                setSneaking(false)
                camera.simdPosition = arrived
                shown = nil
            }
        }

        var now = Hud()
        if let gun = gun, let hero = hero {
            now = Hud(armed: true, held: hero.heldIndex, rounds: hero.loaded, spare: hero.spare, aiming: aiming,
                      title: "")
            if gun.kind == .thrown {
                now.title = String(hero.loaded)
            } else if gun.shoots {
                now.title = "\(hero.loaded) / \(hero.spare)"
            }
        } else {
            // Flying, or empty hands.
            now.held = hero?.heldIndex ?? -1
        }
        if let gun = gun, gun.kind == .item, let hero = hero {
            now.item = true
            now.title = String(hero.loaded)
        }
        now.health = health
        now.pain = (pain * 20).rounded() / 20
        now.dead = deadFor >= 0
        now.lives = lives
        now.hit = hitLeft > 0
        if let held = charge { now.power = (min(1, held) * 40).rounded() / 40 }
        if now != hud {
            hud = now
            let tell = hudChanged
            DispatchQueue.main.async { tell?(now) }
        }
    }

    // You've just arrived: everyone goes back to not knowing you're here.
    private func calm() {
        grace = 4
        for soldier in soldiers { soldier.relax() }
    }

    // A shot wakes everyone near enough to hear it.
    private func alarm() {
        for soldier in soldiers where soldier.alive && simd_distance(soldier.node.simdPosition, feet) < 2000 {
            soldier.warn()
        }
    }

    // The men with rifles spot you, turn, and shoot in short bursts. No more than three at once.
    // The ranges, timings and hit chances are our own.
    private func fight(_ solid: Solid, _ step: Float, moving: Bool) {
        grace = max(0, grace - step)
        let chest = feet + SIMD3<Float>(0, sneaking ? 80 : 125, 0)
        var ready: [(soldier: Soldier, far: Float)] = []
        for soldier in soldiers where soldier.armed {
            if soldier.flashLeft > 0 {
                soldier.flashLeft -= step
                if soldier.flashLeft <= 0 { soldier.flash(false) }
            }
            if !soldier.alive || deadFor >= 0 || grace > 0 {
                if soldier.alert && deadFor >= 0 { soldier.relax() }
                continue
            }
            let place = soldier.node.simdPosition
            let far = simd_distance(place, feet)
            soldier.lookIn -= step
            if soldier.lookIn <= 0 {
                soldier.lookIn = 0.3
                let eyes = place + SIMD3<Float>(0, 140, 0)
                let ahead = soldier.node.simdOrientation.act(SIMD3<Float>(0, 0, 1))
                // Until something tips him off he only notices what's in front of him, or right beside him.
                let noticed = soldier.alert || far < 400 || simd_dot(ahead, feet - place) > 0.3 * far
                soldier.sees = far < 2800 && noticed && solid.reach(eyes, chest) >= 1
                if soldier.sees { soldier.warn() }
            }
            if !soldier.alert { continue }
            if soldier.sees {
                soldier.lost = 0
                soldier.aim(at: feet, step)
                if soldier.ready { ready.append((soldier, far)) }
            } else {
                soldier.burst = 0
                soldier.lost += step
                if soldier.lost > 6 { soldier.relax() }
            }
        }
        ready.sort { $0.far < $1.far }
        for (soldier, far) in ready.prefix(3) {
            soldier.wait -= step
            if soldier.wait > 0 { continue }
            if soldier.burst == 0 { soldier.burst = 3 }
            soldier.burst -= 1
            soldier.wait = soldier.burst > 0 ? 0.13 : Float.random(in: 1.2...2.2)
            soldier.flash(true)
            soldier.flashLeft = 0.06
            sounds?.play("GunAK2K_Shot", loudness(soldier.node.simdPosition) * 0.6)
            var chance = max(0.08, 0.45 - far / 6000)
            if moving { chance *= 0.65 }
            if sneaking { chance *= 0.8 }
            if Float.random(in: 0..<1) < chance { wound() }
            if deadFor >= 0 { return }
        }
    }

    private func wound() {
        // 7 is what one hit takes in the PC clip; the other levels are our own.
        health = max(0, health - [4, 5, 7, 10][max(0, min(3, difficulty))])
        pain = 1
        if health == 0 {
            deadFor = 0
            action = 0
            charge = nil
            // Chris's own lines are in the streams file, so these come from the level's sound bank.
            sounds?.play("Male_Agony_4-large")
        } else if painQuiet == 0 {
            painQuiet = 0.9
            sounds?.play(Bool.random() ? "Male_Argh_Slim_1" : "Male_Grunt_2a-large", 0.8)
        }
    }

    // One bullet or pellet.
    private func fire(_ solid: Solid, _ start: SIMD3<Float>, _ direction: SIMD3<Float>, damage: Int) {
        let wall = solid.shoot(from: start, along: direction)
        var reach = wall.map { simd_distance(start, $0.point) } ?? Float.infinity
        var target: (soldier: Soldier, bone: String)?
        for soldier in soldiers {
            if let found = soldier.strike(start, direction), found.distance < reach {
                reach = found.distance
                target = (soldier, found.bone)
            }
        }
        if let target = target {
            hurt(target.soldier, damage, target.bone, feet)
            hitLeft = 0.15
        } else if let hit = wall {
            leaveMark(hit.point, simd_dot(hit.normal, direction) > 0 ? -hit.normal : hit.normal)
        }
    }

    // The wrench hits the closest man in front of you.
    private func swing(_ solid: Solid, damage: Int) {
        let forward = SIMD3<Float>(-sin(yaw), 0, -cos(yaw))
        let chest = feet + SIMD3<Float>(0, 110, 0)
        var target: Soldier?
        var closest: Float = 180
        for soldier in soldiers where soldier.alive {
            let to = soldier.node.simdPosition - feet
            let flat = SIMD3<Float>(to.x, 0, to.z)
            let far = simd_length(flat)
            if far < closest, abs(to.y) < 120, simd_dot(flat, forward) > far * 0.55,
               solid.reach(chest, soldier.node.simdPosition + SIMD3<Float>(0, 110, 0)) >= 1 {
                closest = far
                target = soldier
            }
        }
        if let target = target {
            hurt(target, damage, "SPINE", feet)
            sounds?.play("Punch_Body_Weapon1")
            hitLeft = 0.15
        }
    }

    // Puts a copy of what he's throwing at his hand, unless a wall is in between.
    private func leaveHand(_ held: Gun) -> SCNNode {
        let node = held.node.clone()
        node.isHidden = false
        let forward = SIMD3<Float>(-sin(yaw), 0, -cos(yaw))
        let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
        let head = feet + SIMD3<Float>(0, 190, 0)  // he lets go at the top of the jump
        let ahead: SIMD3<Float> = forward * 40 + right * 20
        let clear = (solid?.reach(head, head + ahead) ?? 1) >= 1
        node.simdPosition = clear ? head + ahead : head
        return node
    }

    private func throwBottle(_ look: SIMD3<Float>, held: Gun) {
        guard let world = marks?.parent else { return }
        let node = leaveHand(held)
        useGameFire()
        let rag = SCNNode(geometry: flameShape)
        rag.simdScale = SIMD3<Float>(0.35, 0.5, 0.35)
        rag.simdPosition = SIMD3<Float>(0, 12, 0)
        rag.constraints = [SCNBillboardConstraint()]
        node.addChildNode(rag)
        world.addChildNode(node)
        bottles.append((node, look * (600 + 900 * power) + SIMD3<Float>(0, 250, 0), 0))
    }

    // Flying bottles and the fires they leave.
    private func burn(_ step: Float) {
        guard let solid = solid else { return }
        trail -= step
        if trail <= 0 {
            trail = 0.03
            for bottle in bottles { puff(flameShape, at: bottle.node.simdPosition, size: 0.45, grow: 0.2, time: 0.3) }
        }
        for i in bottles.indices.reversed() {
            var bottle = bottles[i]
            let from = bottle.node.simdPosition
            bottle.speed.y -= 1200 * step
            bottle.age += step
            let to = from + bottle.speed * step
            let part = solid.reach(from, to)
            let onMan = soldiers.contains {
                $0.alive && simd_distance($0.node.simdPosition + SIMD3<Float>(0, 90, 0), to) < 60
            }
            if part < 1 || onMan || bottle.age > 4 {
                // Just short of what it hit, then down to the floor.
                let hit = from + (to - from) * max(0, min(1, part) - 0.05)
                let ground = solid.floorHeight(hit.x, hit.z, below: hit.y + 20) ?? hit.y
                startFire(SIMD3<Float>(hit.x, ground, hit.z))
                sounds?.play("Molatov_Explode\(Int.random(in: 1...3))", loudness(hit))
                bottle.node.removeFromParentNode()
                bottles.remove(at: i)
            } else {
                bottle.node.simdPosition = to
                bottle.node.simdEulerAngles += SIMD3<Float>(step * 9, 0, 0)
                bottles[i] = bottle
            }
        }
        crackle -= step
        if crackle <= 0, let near = fires.map({ loudness($0.place) }).max() {
            sounds?.play("Flame", near * 0.7)
            crackle = 1.8
        }
        for i in fires.indices.reversed() {
            fires[i].left -= step
            fires[i].tick -= step
            let age = 6 - fires[i].left
            let strength = min(1, max(0, fires[i].left))
            for (number, flame) in fires[i].node.childNodes.enumerated() {
                // Each flame rises, shrinks and fades, then starts again at the bottom.
                let rise = (age * 1.4 + Float(number) * 0.37).truncatingRemainder(dividingBy: 1)
                let size = (1.2 - rise * 0.7) * Float.random(in: 0.85...1.15) * strength
                flame.simdPosition.y = 20 + rise * 110
                flame.simdScale = SIMD3<Float>(size, size * 1.4, size)
                flame.opacity = CGFloat(1 - rise * rise)
            }
            if fires[i].tick <= 0 {
                fires[i].tick = 0.5
                for soldier in soldiers where soldier.alive {
                    let to = soldier.node.simdPosition - fires[i].place
                    let low = fires[i].place + SIMD3<Float>(0, 60, 0)
                    let body = soldier.node.simdPosition + SIMD3<Float>(0, 90, 0)
                    if hypot(to.x, to.z) < 170, abs(to.y) < 150, solid.reach(low, body) >= 1 {
                        hurt(soldier, fires[i].damage, "SPINE", fires[i].place)
                    }
                }
            }
            if fires[i].left <= 0 {
                fires[i].node.removeFromParentNode()
                fires.remove(at: i)
            }
        }
    }

    // A short-lived picture that fades away: fire trails, smoke and blasts.
    private func puff(_ shape: SCNPlane, at place: SIMD3<Float>, size: Float, grow: CGFloat, time: TimeInterval) {
        guard let world = marks?.parent else { return }
        let node = SCNNode(geometry: shape)
        node.simdPosition = place
        node.simdScale = SIMD3<Float>(size, size, size)
        node.constraints = [SCNBillboardConstraint()]
        world.addChildNode(node)
        node.runAction(.sequence([.group([.scale(to: grow, duration: time), .fadeOut(duration: time)]),
                                  .removeFromParentNode()]))
    }

    private func throwGrenade(_ look: SIMD3<Float>, held: Gun) {
        guard let world = marks?.parent else { return }
        useGameFire()
        let node = leaveHand(held)
        world.addChildNode(node)
        // The PC game goes off about 3.4 seconds after the throw.
        grenades.append((node, look * (600 + 900 * power) + SIMD3<Float>(0, 250, 0), 3.4, 0, held.damage))
    }

    // Grenades bounce and roll until the fuse runs out.
    private func fly(_ step: Float) {
        guard let solid = solid, step > 0 else { return }
        for i in grenades.indices.reversed() {
            var grenade = grenades[i]
            grenade.fuse -= step
            grenade.puff -= step
            grenade.speed.y -= 1200 * step
            let from = grenade.node.simdPosition
            var to = from + grenade.speed * step
            let found = solid.cast(from, to)
            if found.part < 1 {
                // Face the side it came from, then bounce and lose most of the speed.
                let normal = simd_dot(found.normal, grenade.speed) > 0 ? -found.normal : found.normal
                let into = simd_dot(grenade.speed, normal)
                if into < -150 { sounds?.play("Grenade_Land", loudness(from) * 0.8) }
                grenade.speed = (grenade.speed - normal * (2 * into)) * 0.45
                to = from + (to - from) * found.part + normal * 4
            }
            grenade.node.simdPosition = to
            if simd_length(grenade.speed) > 60 {
                grenade.node.simdEulerAngles += SIMD3<Float>(step * 8, 0, 0)
            }
            if grenade.puff <= 0 {
                grenade.puff = 0.08
                puff(smokeShape, at: to, size: 0.5, grow: 1.4, time: 0.7)
            }
            if grenade.fuse <= 0 {
                grenade.node.removeFromParentNode()
                grenades.remove(at: i)
                explode(solid, to, damage: grenade.damage)
            } else {
                grenades[i] = grenade
            }
        }
    }

    private func explode(_ solid: Solid, _ place: SIMD3<Float>, damage: Int) {
        let middle = place + SIMD3<Float>(0, 40, 0)
        puff(flameShape, at: middle, size: 1.5, grow: 7, time: 0.35)
        for _ in 0..<8 {
            let off = SIMD3<Float>(Float.random(in: -90...90), Float.random(in: 0...120), Float.random(in: -90...90))
            puff(flameShape, at: middle + off, size: 1, grow: 3, time: 0.5)
            puff(smokeShape, at: middle + off, size: 2, grow: 8, time: 1.6)
        }
        sounds?.play(Bool.random() ? "Exp2" : "Exp3", max(0.15, loudness(place)))
        for soldier in soldiers where soldier.alive {
            let body = soldier.node.simdPosition + SIMD3<Float>(0, 90, 0)
            let far = simd_distance(body, middle)
            // Walls give cover; further away hurts less.
            if far < 450, solid.reach(middle, body) >= 1 {
                hurt(soldier, Int(Float(damage) * min(1, 1.3 - far / 450)), "SPINE", place)
                hitLeft = 0.15
            }
        }
    }

    // Dresses our flames in the game's own fire picture, coloured orange.
    private func useGameFire() {
        guard let picture = hero?.fireImage, let material = flameShape.firstMaterial else { return }
        material.diffuse.contents = picture
        material.multiply.contents = UIColor(red: 1, green: 0.5, blue: 0.15, alpha: 1)
    }

    private func startFire(_ place: SIMD3<Float>) {
        guard let world = marks?.parent else { return }
        useGameFire()
        // The burst when the bottle breaks.
        let burst = SCNNode(geometry: flameShape)
        burst.simdPosition = place + SIMD3<Float>(0, 60, 0)
        burst.constraints = [SCNBillboardConstraint()]
        world.addChildNode(burst)
        burst.runAction(.sequence([.group([.scale(to: 5, duration: 0.35), .fadeOut(duration: 0.35)]),
                                   .removeFromParentNode()]))
        let fire = SCNNode()
        fire.simdPosition = place
        for i in 0..<22 {
            let angle = Float(i) * 2.4  // spreads them evenly over a circle
            let out = 150 * (Float(i) / 22).squareRoot()
            let flame = SCNNode(geometry: flameShape)
            flame.simdPosition = SIMD3<Float>(cos(angle) * out, 30, sin(angle) * out)
            flame.constraints = [SCNBillboardConstraint()]
            fire.addChildNode(flame)
        }
        world.addChildNode(fire)
        fires.append((fire, place, 6, 0, 15))
    }

    // Quieter the further off it is.
    private func loudness(_ place: SIMD3<Float>) -> Float {
        max(0, 1 - simd_distance(place, feet) / 4000)
    }

    private func hurt(_ soldier: Soldier, _ damage: Int, _ bone: String, _ from: SIMD3<Float>) {
        let wasAlive = soldier.alive
        soldier.hit(damage, bone: bone, from: from)
        guard wasAlive else { return }
        let volume = loudness(soldier.node.simdPosition)
        sounds?.play(Bool.random() ? "Flesh_1-DR1_85-4" : "Flesh_3-DR1_85-11", volume)
        if soldier.alive {
            sounds?.play(Bool.random() ? "Male_Argh_Slim_1" : "Male_Grunt_2a-large", volume * 0.8)
        } else {
            sounds?.play("Male_Agony_4-large", volume)
            let bank = sounds
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) {
                bank?.play(Bool.random() ? "BodyFall_1" : "BodyFall_3", volume)
            }
        }
    }

    private func footsteps(_ moved: Float, _ speed: Float) {
        guard grounded, moved > 0.1 else { return }
        walked += moved
        if walked < (speed > 160 ? 130 : 75) { return }
        walked = 0
        leftFoot.toggle()
        let volume: Float = sneaking ? 0.15 : (speed > 160 ? 0.5 : 0.3)
        sounds?.play("Road_\(leftFoot ? "Left" : "Right")_\(Int.random(in: 1...3))", volume)
    }

    private func startReload() {
        reloadLength = hero?.gun?.oneByOne == true ? 0.32 : max(0.1, hero?.reloadTime ?? 1.5)
        reloading = reloadLength
        sounds?.play(Pilot.reloadSounds[hero?.gun?.name ?? ""] ?? "", 0.8)
    }

    private func leaveMark(_ point: SIMD3<Float>, _ normal: SIMD3<Float>) {
        guard let marks = marks else { return }
        let node = SCNNode(geometry: markShape)
        node.simdPosition = point + normal * 3
        node.simdOrientation = normal.z < -0.999
            ? simd_quatf(angle: Float.pi, axis: SIMD3<Float>(0, 1, 0))
            : simd_quatf(from: SIMD3<Float>(0, 0, 1), to: normal)
        marks.addChildNode(node)
        // Only the newest sixty stay.
        if marks.childNodes.count > 60 { marks.childNodes.first?.removeFromParentNode() }
    }

    private func setSneaking(_ on: Bool) {
        if on == sneaking { return }
        sneaking = on
        let tell = sneakChanged
        DispatchQueue.main.async { tell?(on) }
    }

    private func walk(_ solid: Solid, _ velocity: SIMD3<Float>, _ step: Float) {
        let travel: SIMD3<Float> = velocity * step
        // Small hops, so a fast frame can't jump through a wall.
        let hops = max(1, Int((simd_length(travel) / 12).rounded(.up)))
        for _ in 0..<hops {
            feet = solid.pushOut(feet + travel / Float(hops))
        }
        fall = max(-2500, fall - 1800 * step)
        let next = feet.y + fall * step
        if fall > 0 {
            let top = feet + SIMD3<Float>(0, 170, 0)
            if solid.reach(top, top + SIMD3<Float>(0, fall * step + 5, 0)) < 1 {
                fall = 0
                return
            }
        }
        if fall <= 0, let ground = solid.floorHeight(feet.x, feet.z, below: feet.y + 45),
           next <= ground || (grounded && ground >= feet.y - 45) {
            feet.y = ground
            fall = 0
            grounded = true
            safe = feet
        } else {
            feet.y = next
            grounded = false
        }
        // Fell out of the world: go back.
        if feet.y < solid.lowest - 500, let back = safe {
            feet = back
            fall = 0
        }
    }
}

// A side view of a gun, drawn from the player's own model, muzzle to the left.
func weaponIcon(_ gun: SCNNode) -> UIImage? {
    let copy = gun.clone()
    copy.isHidden = false
    copy.simdTransform = matrix_identity_float4x4
    let muzzle = copy.childNode(withName: "flash", recursively: false)
    let tip = muzzle?.simdPosition
    muzzle?.removeFromParentNode()

    var low = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
    var high = -low
    for child in copy.childNodes where child.geometry != nil {
        let box = child.boundingBox
        low = simd_min(low, SIMD3<Float>(box.min))
        high = simd_max(high, SIMD3<Float>(box.max))
    }
    if low.x > high.x { return nil }
    let size = high - low
    let middle = (low + high) / 2
    // Longest side is the barrel, the next one is the height.
    let order = [0, 1, 2].sorted { size[$0] > size[$1] }
    // The muzzle is in front of the grip and above it.
    let towards = tip ?? middle
    var left = SIMD3<Float>(0, 0, 0)
    var up = SIMD3<Float>(0, 0, 0)
    left[order[0]] = towards[order[0]] < 0 ? 1 : -1
    up[order[1]] = towards[order[1]] < 0 ? -1 : 1
    let turn = simd_float3x3(rows: [left, up, simd_cross(left, up)])
    let shift = -(turn * middle)
    let holder = SCNNode()
    holder.simdTransform = simd_float4x4(SIMD4<Float>(turn.columns.0, 0), SIMD4<Float>(turn.columns.1, 0),
                                         SIMD4<Float>(turn.columns.2, 0), SIMD4<Float>(shift, 1))
    holder.addChildNode(copy)

    let width: CGFloat = 264, height: CGFloat = 120
    let camera = SCNCamera()
    camera.usesOrthographicProjection = true
    camera.orthographicScale = Double(max(size[order[1]] / 2, size[order[0]] / 2 * Float(height / width))) * 1.12
    camera.zNear = 1
    camera.zFar = Double(size[order[0]]) * 8
    let eye = SCNNode()
    eye.camera = camera
    eye.simdPosition = SIMD3<Float>(0, 0, size[order[0]] * 3)
    let scene = SCNScene()
    scene.rootNode.addChildNode(holder)
    scene.rootNode.addChildNode(eye)

    let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    renderer.scene = scene
    renderer.pointOfView = eye
    return renderer.snapshot(atTime: 0, with: CGSize(width: width, height: height), antialiasingMode: .multisampling4X)
}

// The game's weapon wheel: eight places around a small centre with the ammo count.
final class WeaponWheel: UIView {
    private var slices: [CAShapeLayer] = []
    private var pictures: [UIImageView] = []
    private let count = UILabel(frame: CGRect(x: 0, y: 0, width: 80, height: 24))
    private(set) var lit: Int?

    func setIcon(_ place: Int, _ image: UIImage?) {
        if place < pictures.count { pictures[place].image = image }
    }

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 280, height: 280))
        isUserInteractionEnabled = false
        let middle = CGPoint(x: 140, y: 140)
        for place in 0..<8 {
            let angle = CGFloat(place) * CGFloat.pi / 4 - CGFloat.pi / 2
            let path = UIBezierPath(arcCenter: middle, radius: 138, startAngle: angle - 0.37,
                                    endAngle: angle + 0.37, clockwise: true)
            path.addArc(withCenter: middle, radius: 47, startAngle: angle + 0.31,
                        endAngle: angle - 0.31, clockwise: false)
            path.close()
            let slice = CAShapeLayer()
            slice.path = path.cgPath
            slice.strokeColor = UIColor(white: 1, alpha: 0.45).cgColor
            slice.lineWidth = 2
            layer.addSublayer(slice)
            slices.append(slice)
        }
        for place in 0..<8 {
            let angle = CGFloat(place) * CGFloat.pi / 4 - CGFloat.pi / 2
            let picture = UIImageView(frame: CGRect(x: 0, y: 0, width: 72, height: 44))
            picture.center = CGPoint(x: middle.x + cos(angle) * 100, y: middle.y + sin(angle) * 100)
            picture.contentMode = .scaleAspectFit
            picture.tintColor = .white
            addSubview(picture)
            pictures.append(picture)
        }
        // A dark middle, so the crosshair behind doesn't cross the number.
        let hub = CAShapeLayer()
        hub.path = UIBezierPath(ovalIn: CGRect(x: middle.x - 44, y: middle.y - 44, width: 88, height: 88)).cgPath
        hub.fillColor = UIColor(white: 0.08, alpha: 1).cgColor
        layer.addSublayer(hub)
        count.center = middle
        count.textAlignment = .center
        count.textColor = .white
        count.font = .boldSystemFont(ofSize: 17)
        addSubview(count)
        light(nil, "")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setIcons(_ images: [UIImage?]) {
        for (picture, image) in zip(pictures, images) { picture.image = image }
    }

    func light(_ place: Int?, _ text: String) {
        lit = place
        count.text = text
        for (i, slice) in slices.enumerated() {
            slice.fillColor = UIColor(white: i == place ? 1 : 0, alpha: i == place ? 0.3 : 0.4).cgColor
        }
    }
}

// The joystick stays in its corner; dragging anywhere else looks around. Plus the buttons.
final class FlyView: SCNView {
    let pilot = Pilot()
    private var moveTouch: UITouch?
    private var lookTouch: UITouch?
    private let ring = UIView(frame: CGRect(x: 0, y: 0, width: 120, height: 120))
    private let knob = UIView(frame: CGRect(x: 0, y: 0, width: 52, height: 52))
    private let jumpButton = UIButton(type: .system)
    private let sneakButton = UIButton(type: .system)
    private let gunButton = UIButton(type: .system)
    private let gunIcon = UIImageView(frame: CGRect(x: 10, y: 4, width: 80, height: 40))
    private let gunAmmo = UILabel(frame: CGRect(x: 7, y: 39, width: 84, height: 16))
    private let wheel = WeaponWheel(frame: .zero)
    private var icons: [UIImage?] = []
    private var slots: [Int?] = []  // what sits in each of the eight places
    private var wheelStart = CGPoint.zero
    private var latest = Hud()
    private var seen: [Int: Int] = [:]  // rounds in each gun's magazine
    private let fireButton = UIButton(type: .system)
    private let aimButton = UIButton(type: .system)
    private let reloadButton = UIButton(type: .system)
    private let crosshair = UIImageView(frame: CGRect(x: 0, y: 0, width: 30, height: 30))
    private let powerBar = UIView(frame: CGRect(x: 0, y: 0, width: 80, height: 8))
    private let powerFill = UIView(frame: CGRect(x: 1, y: 1, width: 0, height: 6))
    private var armed = false
    private var swipeFrom: CGPoint?  // where the finger was when the wrench lit up
    private var swiped = false
    private var lives = 0
    private let healthBack = UIView(frame: CGRect(x: 0, y: 0, width: 150, height: 44))
    private let healthFill = UIView(frame: CGRect(x: 3, y: 3, width: 144, height: 8))
    private let redness = UIView()
    private let deathNote = UILabel()

    // The top left of the PC screen: health, an empty second bar and four circles.
    private func addHealth() {
        redness.backgroundColor = .red
        redness.alpha = 0
        redness.isUserInteractionEnabled = false
        addSubview(redness)
        healthBack.isUserInteractionEnabled = false
        for (y, height) in [(CGFloat(0), CGFloat(14)), (17, 12)] {
            let frame = UIView(frame: CGRect(x: 0, y: y, width: 150, height: height))
            frame.layer.borderWidth = 1.5
            frame.layer.borderColor = UIColor(white: 1, alpha: 0.5).cgColor
            frame.layer.cornerRadius = 3
            frame.backgroundColor = UIColor(white: 0, alpha: 0.3)
            healthBack.addSubview(frame)
        }
        for i in 0..<4 {
            let circle = UIView(frame: CGRect(x: CGFloat(i) * 15, y: 32, width: 13, height: 13))
            circle.layer.cornerRadius = 6.5
            circle.layer.borderWidth = 1.5
            circle.layer.borderColor = UIColor(white: 1, alpha: 0.5).cgColor
            healthBack.addSubview(circle)
        }
        healthFill.backgroundColor = .green
        healthBack.addSubview(healthFill)
        addSubview(healthBack)
        deathNote.text = "YOU DIED"
        deathNote.textColor = .white
        deathNote.font = .boldSystemFont(ofSize: 40)
        deathNote.sizeToFit()
        deathNote.isHidden = true
        addSubview(deathNote)
    }

    private func showHealth(_ hud: Hud) {
        let part = CGFloat(max(0, min(100, hud.health))) / 100
        healthFill.frame.size.width = 144 * part
        // Green when full, yellow a bit over half, then towards red.
        let hue = part > 0.6 ? 0.165 + (part - 0.6) / 0.4 * 0.168 : max(0, (part - 0.15) / 0.45 * 0.165)
        healthFill.backgroundColor = UIColor(hue: hue, saturation: 1, brightness: 1, alpha: 1)
        redness.alpha = hud.dead ? 0.55 : CGFloat(hud.pain) * 0.55
        deathNote.isHidden = !hud.dead
    }

    func addControls() {
        addHealth()
        for (circle, fill) in [(ring, 0.12), (knob, 0.45)] {
            circle.layer.cornerRadius = circle.bounds.width / 2
            circle.backgroundColor = UIColor(white: 1, alpha: CGFloat(fill))
            circle.isUserInteractionEnabled = false
            addSubview(circle)
        }
        ring.layer.borderWidth = 2
        for (button, title) in [(jumpButton, "Jump"), (sneakButton, "Sneak"), (gunButton, ""),
                                (fireButton, "Fire"), (aimButton, "Aim"), (reloadButton, "Reload")] {
            button.setTitle(title, for: .normal)
            button.setTitleColor(.white, for: .normal)
            button.titleLabel?.font = .boldSystemFont(ofSize: 15)
            button.frame = CGRect(x: 0, y: 0, width: 72, height: 72)
            button.layer.cornerRadius = 36
            button.layer.borderWidth = 2
            button.layer.borderColor = UIColor(white: 1, alpha: 0.5).cgColor
            button.backgroundColor = UIColor(white: 0, alpha: 0.35)
            addSubview(button)
        }
        // React as the finger lands, not when it lifts.
        jumpButton.addTarget(self, action: #selector(jumpDown), for: .touchDown)
        sneakButton.addTarget(self, action: #selector(sneakDown), for: .touchDown)
        gunButton.addTarget(self, action: #selector(gunTapped), for: .touchUpInside)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(gunHeld(_:)))
        hold.minimumPressDuration = 0.2
        hold.allowableMovement = 200
        gunButton.addGestureRecognizer(hold)
        gunButton.isHidden = pilot.hero?.guns.isEmpty != false
        // The game's weapon box: picture, ammo in the bottom left corner, no name.
        gunButton.frame.size = CGSize(width: 96, height: 58)
        gunButton.layer.cornerRadius = 4
        gunButton.layer.borderWidth = 1.5
        gunAmmo.textColor = .white
        gunAmmo.font = .boldSystemFont(ofSize: 13)
        gunButton.addSubview(gunAmmo)
        gunIcon.contentMode = .scaleAspectFit
        gunIcon.tintColor = .white
        gunButton.addSubview(gunIcon)

        let guns = pilot.hero?.guns ?? []
        // The game's pictures; a level without them gets a drawing of the model.
        icons = guns.map { pilot.hero?.icons[$0.name] ?? weaponIcon($0.node) }
        // Places as in the game: shotgun on top, then wrench, Molotov, medkit, revolver.
        // The game lets you carry one long gun. Here the AK and pistol get the spare places to test.
        // Empty hands are our own extra: swipe right on the wrench.
        let places = ["Shotgun", "Wrench", "Molotov", "Medkit", "Revolver", "Pistol", "Grenade", "AK"]
        slots = places.map { name -> Int? in guns.firstIndex { $0.name == name } }
        wheel.setIcons(slots.map { slot -> UIImage? in
            guard let slot = slot else { return nil }
            return icon(slot)
        })
        wheel.isHidden = true
        gunIcon.image = icon(-1)
        pilot.wheelByPad = { [weak self] open, x, y in
            guard let self = self else { return }
            if !open {
                self.closeWheel()
            } else {
                if self.wheel.isHidden { self.openWheel() }
                if hypot(x, y) > 0.5 { self.aimWheel(x, y) }
            }
        }
        fireButton.frame.size = CGSize(width: 84, height: 84)
        fireButton.layer.cornerRadius = 42
        for button in [aimButton, reloadButton] {
            button.frame.size = CGSize(width: 62, height: 62)
            button.layer.cornerRadius = 31
            button.titleLabel?.font = .boldSystemFont(ofSize: 13)
        }
        fireButton.addTarget(self, action: #selector(fireDown), for: .touchDown)
        fireButton.addTarget(self, action: #selector(fireUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        // Dragging from Fire turns the camera, so you can track while shooting.
        fireButton.addTarget(self, action: #selector(fireDragged(_:event:)), for: [.touchDragInside, .touchDragOutside])
        aimButton.addTarget(self, action: #selector(aimDown), for: .touchDown)
        reloadButton.addTarget(self, action: #selector(reloadDown), for: .touchDown)
        crosshair.tintColor = .white
        crosshair.contentMode = .scaleAspectFit
        crosshair.isUserInteractionEnabled = false
        addSubview(crosshair)
        powerBar.backgroundColor = UIColor(white: 0, alpha: 0.5)
        powerBar.layer.borderWidth = 1
        powerBar.layer.borderColor = UIColor(white: 1, alpha: 0.6).cgColor
        powerBar.isUserInteractionEnabled = false
        powerBar.isHidden = true
        powerFill.backgroundColor = .systemYellow
        powerBar.addSubview(powerFill)
        addSubview(powerBar)
        addSubview(wheel)
        if pilot.sounds == nil {
            let note = UILabel()
            note.text = "No sound: put the level's .WHD and .WAV next to its ZIP"
            note.textColor = .white
            note.font = .boldSystemFont(ofSize: 12)
            note.sizeToFit()
            note.center = CGPoint(x: UIScreen.main.bounds.width / 2, y: 62)
            addSubview(note)
            UIView.animate(withDuration: 1, delay: 6, options: [], animations: { note.alpha = 0 })
        }
        pilot.hudChanged = { [weak self] hud in
            guard let self = self else { return }
            self.latest = hud
            if hud.lives != self.lives {
                self.lives = hud.lives
                self.seen = [:]
            }
            if hud.armed { self.seen[hud.held] = hud.rounds }
            self.showHealth(hud)
            self.gunAmmo.text = hud.title
            self.gunIcon.image = self.icon(hud.held)
            self.aimButton.backgroundColor = hud.aiming ? UIColor.systemBlue : UIColor(white: 0, alpha: 0.35)
            self.armed = hud.armed
            let guns = self.pilot.hero?.guns ?? []
            let name = hud.held >= 0 && hud.held < guns.count ? guns[hud.held].name : ""
            self.crosshair.image = self.pilot.hero?.sights[name]
            self.crosshair.tintColor = hud.hit ? .red : .white
            self.powerBar.isHidden = hud.power < 0
            self.powerFill.frame.size.width = 78 * CGFloat(max(0, hud.power))
            self.refreshGunButtons()
        }
        refreshGunButtons()
        pilot.sneakChanged = { [weak self] on in
            self?.sneakButton.backgroundColor = on ? UIColor.systemBlue : UIColor(white: 0, alpha: 0.35)
        }
        restStick()
    }

    @objc private func jumpDown() { pilot.jumpPressed = true }
    @objc private func sneakDown() { pilot.sneakPressed = true }
    @objc private func gunTapped() { pilot.gunPressed = true }

    // Hold, slide towards a weapon, let go.
    @objc private func gunHeld(_ hold: UILongPressGestureRecognizer) {
        let point = hold.location(in: self)
        switch hold.state {
        case .began:
            wheelStart = point
            openWheel()
        case .changed:
            let x = point.x - wheelStart.x, y = point.y - wheelStart.y
            if hypot(x, y) > 24 { self.aimWheel(x, y) }
        case .ended:
            closeWheel()
        default:
            wheel.isHidden = true
        }
    }

    private func icon(_ held: Int) -> UIImage? {
        if held >= 0, held < icons.count { return icons[held] }
        return pilot.hero?.icons["Hands"] ?? UIImage(systemName: "hand.raised.fill")
    }

    private func openWheel() {
        guard !gunButton.isHidden else { return }
        wheel.isHidden = false
        swipeFrom = nil
        swiped = false
        // With empty hands, the wrench's place shows the hands.
        setWrenchPlace(latest.held == -1)
        pilot.sounds?.play("Selector_On")
        light(slots.firstIndex { $0 == latest.held })
    }

    // x to the right, y downwards. Slot 0 is straight up, then clockwise.
    private func aimWheel(_ x: CGFloat, _ y: CGFloat) {
        let turn = atan2(x, -y) / (2 * CGFloat.pi)
        let place = (Int((turn * 8).rounded()) + 8) % 8
        if place != wheel.lit { pilot.sounds?.play("Scroll_Item") }
        light(place)
        // Keep going right from the wrench to swap it for empty hands, or back.
        if place != 1 {
            swipeFrom = nil
        } else if let from = swipeFrom, abs(y - from.y) <= 20, x >= from.x {
            if !swiped, x - from.x > 34 {
                swiped = true
                setWrenchPlace(slots[1] != -1)
                pilot.sounds?.play("Scroll_Item")
                light(place)
            }
        } else {
            // Start measuring again if the finger moved up, down or back.
            swipeFrom = CGPoint(x: x, y: y)
        }
    }

    private func setWrenchPlace(_ hands: Bool) {
        let wrench = pilot.hero?.guns.firstIndex { $0.name == "Wrench" }
        slots[1] = hands ? -1 : wrench
        wheel.setIcon(1, slots[1].flatMap { icon($0) })
    }

    private func light(_ place: Int?) {
        var text = ""
        if let place = place, let slot = slots[place], slot >= 0, let guns = pilot.hero?.guns, slot < guns.count,
           guns[slot].kind != .melee {
            // Only the gun in hand is in the HUD, so remember the others as they were last seen.
            text = String(seen[slot] ?? guns[slot].magazine)
        }
        wheel.light(place, text)
    }

    private func closeWheel() {
        guard !wheel.isHidden else { return }
        wheel.isHidden = true
        if let place = wheel.lit, let slot = slots[place] { pilot.picked = slot }
    }
    @objc private func fireDown() {
        pilot.fireHeld = true
        pilot.fireTapped = true
    }
    @objc private func fireUp() { pilot.fireHeld = false }
    @objc private func aimDown() { pilot.aimToggled.toggle() }
    @objc private func reloadDown() { pilot.reloadPressed = true }
    @objc private func fireDragged(_ button: UIButton, event: UIEvent) {
        guard let touch = event.touches(for: button)?.first else { return }
        turn(touch)
    }

    private func turn(_ touch: UITouch) {
        let point = touch.location(in: self)
        let before = touch.previousLocation(in: self)
        let speed = 0.006 * pilot.lookScale
        pilot.yaw -= Float(point.x - before.x) * speed
        pilot.pitch = max(-1.5, min(1.5, pilot.pitch - Float(point.y - before.y) * speed))
    }

    private func refreshGunButtons() {
        for view in [fireButton, aimButton, reloadButton, crosshair] as [UIView] {
            view.isHidden = !armed || !showButtons || latest.dead
        }
        if latest.item {
            aimButton.isHidden = true
            reloadButton.isHidden = true
        }
        if fireButton.isHidden { pilot.fireHeld = false }
    }

    var showButtons = true {
        didSet {
            jumpButton.isHidden = !showButtons
            sneakButton.isHidden = !showButtons
            gunButton.isHidden = !showButtons || pilot.hero?.guns.isEmpty != false
            if !showButtons { wheel.isHidden = true }
            refreshGunButtons()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        jumpButton.center = CGPoint(x: bounds.width - 100, y: bounds.height - 105)
        sneakButton.center = CGPoint(x: bounds.width - 190, y: bounds.height - 80)
        // Top right corner, where the game has it.
        gunButton.center = CGPoint(x: bounds.width - safeAreaInsets.right - 56, y: safeAreaInsets.top + 42)
        fireButton.center = CGPoint(x: bounds.width - 195, y: bounds.height - 170)
        aimButton.center = CGPoint(x: bounds.width - 285, y: bounds.height - 125)
        reloadButton.center = CGPoint(x: bounds.width - 190, y: bounds.height - 265)
        crosshair.center = CGPoint(x: bounds.midX, y: bounds.midY)
        powerBar.center = CGPoint(x: bounds.midX, y: bounds.height * 0.86)
        wheel.center = CGPoint(x: bounds.midX, y: bounds.midY)
        // Under the Back and Teleport buttons.
        healthBack.frame.origin = CGPoint(x: safeAreaInsets.left + 16, y: safeAreaInsets.top + 52)
        redness.frame = bounds
        deathNote.center = CGPoint(x: bounds.midX, y: bounds.height * 0.35)
        if moveTouch == nil { restStick() }
    }

    // Where the joystick waits when no thumb is on it.
    private func restStick() {
        ring.center = CGPoint(x: 130, y: bounds.height - 115)
        knob.center = ring.center
        ring.alpha = 0.6
        knob.alpha = 0.6
        ring.layer.borderColor = UIColor(white: 1, alpha: 0.5).cgColor
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let point = touch.location(in: self)
            // Only a touch on or right around the joystick moves. It never jumps to your thumb.
            if moveTouch == nil, hypot(point.x - ring.center.x, point.y - ring.center.y) < 105 {
                moveTouch = touch
                ring.alpha = 1
                knob.alpha = 1
                steer(point)
            } else if lookTouch == nil {
                lookTouch = touch
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if touch === moveTouch {
                steer(touch.location(in: self))
            } else if touch === lookTouch {
                turn(touch)
            }
        }
    }

    // How far the thumb is from the middle of the joystick.
    private func steer(_ point: CGPoint) {
        var x = (point.x - ring.center.x) / 60
        var y = (point.y - ring.center.y) / 60
        let far = hypot(x, y)
        if far > 1 {
            x /= far
            y /= far
        }
        pilot.move = CGPoint(x: x, y: y)
        knob.center = CGPoint(x: ring.center.x + x * 60, y: ring.center.y + y * 60)
        // The ring lights up once you're running.
        ring.layer.borderColor = far > 0.85 ? UIColor.systemYellow.cgColor : UIColor(white: 1, alpha: 0.5).cgColor
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { release(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { release(touches) }

    private func release(_ touches: Set<UITouch>) {
        for touch in touches {
            if touch === moveTouch {
                moveTouch = nil
                pilot.move = .zero
                restStick()
            } else if touch === lookTouch {
                lookTouch = nil
            }
        }
    }
}

struct FlySceneView: UIViewRepresentable {
    let world: LevelWorld
    let showFPS: Bool
    let flySpeed: Float
    let walkSpeed: Float
    let flying: Bool
    let thirdPerson: Bool
    let difficulty: Int

    func makeUIView(context: Context) -> FlyView {
        let view = FlyView(frame: .zero)
        view.scene = world.scene
        view.pointOfView = world.camera
        view.isMultipleTouchEnabled = true
        view.pilot.solid = world.solid
        view.pilot.hero = world.hero
        view.pilot.sounds = world.sounds
        view.addControls()
        let marks = SCNNode()
        world.scene.rootNode.addChildNode(marks)
        view.pilot.marks = marks
        view.pilot.soldiers = world.soldiers
        view.pilot.difficulty = difficulty
        view.delegate = view.pilot
        view.rendersContinuously = true
        view.isPlaying = true
        return view
    }

    func updateUIView(_ view: FlyView, context: Context) {
        view.showsStatistics = showFPS
        view.pilot.flySpeed = flySpeed
        view.pilot.walkSpeed = walkSpeed
        view.pilot.flying = flying
        view.showButtons = !flying
        view.pilot.thirdPerson = thirdPerson
    }
}

struct WorldView: View {
    let level: Level
    var difficulty = 2
    let close: () -> Void
    @State private var world: LevelWorld?
    @State private var message = "Loading level..."
    @State private var flying = false
    @State private var thirdPerson = true
    @AppStorage("showFPS") private var showFPS = true
    @AppStorage("args") private var args = ""

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if let world = world {
                FlySceneView(world: world, showFPS: showFPS,
                             flySpeed: Float(launchNumber("-flyspeed", in: args) ?? 600),
                             walkSpeed: Float(launchNumber("-walkspeed", in: args) ?? 400),
                             flying: flying, thirdPerson: thirdPerson, difficulty: difficulty)
                    .ignoresSafeArea()
            } else {
                Text(message).foregroundColor(.white).frame(maxHeight: .infinity).padding()
            }
            HStack {
                Button("Back", action: close)
                if let world = world {
                    if world.hero != nil {
                        Button(thirdPerson ? "1st person" : "3rd person") { thirdPerson.toggle() }
                    }
                    Button(flying ? "Walk" : "Fly") { flying.toggle() }
                    Menu("Teleport") {
                        ForEach(world.spawns) { spawn in
                            Button(spawn.name) { world.camera.simdPosition = spawn.position }
                        }
                    }
                }
                Spacer()
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal)
        }
        .task {
            let url = level.url
            let brightness = Float(launchNumber("-bright", in: args) ?? 1)
            let built = await Task.detached(priority: .userInitiated) {
                Result { try buildWorld(url, brightness: brightness) }
            }.value
            switch built {
            case .success(let ready):
                ready.camera.simdPosition = ready.spawns[0].position
                world = ready
            case .failure(let error):
                message = error.localizedDescription
            }
        }
    }
}
