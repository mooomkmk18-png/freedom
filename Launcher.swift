// FF Launcher v0.1: finds levels in your own game files. No engine yet.
import SwiftUI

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
           url.deletingPathExtension().lastPathComponent.lowercased() != "loader" {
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
                        Text("No levels yet. Copy your Scenes folder into FF Launcher using the Files app, then tap Rescan.")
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
            .navigationTitle("FF Launcher")
            .onAppear(perform: rescan)
            .sheet(item: $running) { run in
                VStack(spacing: 16) {
                    Text(run.level?.name ?? "Normal start").font(.headline)
                    Text("Args: \(run.level == nil || args.isEmpty ? "none" : args)")
                    Text("The engine isn't built yet, so nothing runs.")
                    Button("Back") { running = nil }
                }
                .padding()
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
