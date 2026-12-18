import SwiftUI
import AppKit
import BoardCore

@main
struct Launcher {
    @MainActor static func main() async {
        let args = CommandLine.arguments
        if args.contains("--check") {
            let board = await Feed.shared.sample()
            for tool in ["Codex", "Claude Code", "Cursor"] {
                let rows = board.entries.filter { $0.session.tool == tool }
                let current = rows.filter(\.active).count
                let repos = rows.filter { $0.repositories.count > 1 }.count
                let roots = Set(rows.flatMap(\.locations).filter { $0.workspace.repo != nil }.map(\.id))
                print("\(tool): \(rows.count) sessions, \(current) active/waiting, \(roots.count) Git workspaces, \(repos) multi-repo sessions")
            }
            let contexts = Set(board.entries.flatMap(\.locations).map(\.workspace))
            print("\(contexts.filter { $0.environment != nil }.count) environment labels, \(contexts.filter { !$0.ports.isEmpty }.count) workspaces with listeners")
            return
        }
        if args.contains("--export-art"), let path = args.last {
            let _ = NSApplication.shared
            do { try exportImages(to: URL(fileURLWithPath: path, isDirectory: true)) }
            catch { print(error); exit(1) }
            return
        }
        GhostApp.main()
    }

    @MainActor static func exportImages(to output: URL) throws {
        let icon = ZStack {
            RoundedRectangle(cornerRadius: 190).fill(Ink(dark: true).paper).frame(width: 850, height: 850)
            Fish(dark: true).frame(width: 756, height: 486).offset(x: -28)
        }.frame(width: 1024, height: 1024)
        func save<V: View>(_ view: V, as name: String) throws {
            let renderer = ImageRenderer(content: view)
            guard let image = renderer.cgImage,
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: output.appendingPathComponent(name + ".png"))
        }
        try save(icon, as: "Icon")
        for dark in [true, false] {
            try save(Dashboard(demo: true, exportDark: dark).frame(width: 674, height: 365),
                     as: dark ? "dark" : "light")
        }
    }
}

struct GhostApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        Window("GhostBoard", id: "board") {
            Dashboard(demo: CommandLine.arguments.contains("--demo"))
                .frame(minWidth: 410, minHeight: 330)
        }
        .defaultSize(width: 674, height: 420)
        .defaultPosition(.topTrailing)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands { CommandGroup(replacing: .newItem) { } }
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct WindowOptions: NSViewRepresentable {
    let pinned: Bool
    let dark: Bool
    let system: Bool
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.level = pinned ? .floating : .normal
            window.isMovableByWindowBackground = true
            window.backgroundColor = NSColor(Ink(dark: dark).paper)
            window.appearance = system ? nil : NSAppearance(named: dark ? .darkAqua : .aqua)
        }
    }
}
