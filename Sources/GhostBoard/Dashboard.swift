import SwiftUI
import BoardCore

enum SectionTab: String, CaseIterable {
    case sessions = "会话", resources = "资源", history = "历史"
    var title: String {
        switch self {
        case .sessions: "近期会话"
        case .resources: "工作目录"
        case .history: "会话历史"
        }
    }
}

struct Dashboard: View {
    let demo: Bool
    let exportDark: Bool?
    @State private var board: Board?
    @State private var tab = SectionTab.sessions
    @State private var query = ""
    @State private var search = false
    @FocusState private var focused: Bool
    @State private var selected: String?
    @State private var showSettings = false
    @State private var runningOnly = false
    @State private var refreshToken = 0
    @AppStorage("pinned") private var pinned = true
    @AppStorage("theme") private var theme = "dark"
    @AppStorage("seconds") private var seconds = 8
    @Environment(\.colorScheme) private var systemTheme

    init(demo: Bool = false, exportDark: Bool? = nil) {
        self.demo = demo
        self.exportDark = exportDark
        _board = State(initialValue: demo ? .example() : nil)
    }

    private var palette: Ink {
        Ink(dark: exportDark ?? (theme == "system" ? systemTheme == .dark : theme == "dark"))
    }

    private var items: [Entry] {
        guard let board else { return [] }
        let base = tab == .history ? board.history : board.recent
        return base.filter { (!runningOnly || $0.active) && $0.matches(query) }
    }

    var body: some View {
        let ink = palette
        GeometryReader { geo in
            let compact = geo.size.width < 615
            VStack(spacing: 0) {
                bar(ink, compact: compact)
                divider(ink)
                if let board {
                    if let selected {
                        if let row = board.entries.first(where: { $0.id == selected }) {
                            Detail(entry: row, board: board, ink: ink, back: { self.selected = nil })
                                .id(row.id)
                        } else {
                            VStack(spacing: 16) {
                                Text("此会话已离开最近记录")
                                Button("返回列表") { self.selected = nil }
                            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        list(ink, compact: compact)
                    }
                } else {
                    ProgressView("读取本机会话…").controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                divider(ink)
                footer(ink)
            }
            .padding(.horizontal, compact ? 14 : 19)
            .foregroundStyle(ink.text)
            .background(ink.paper)
            .background { if exportDark == nil { WindowOptions(pinned: pinned, dark: ink.dark, system: theme == "system") } }
        }
        .tint(palette.signal)
        .environment(\.colorScheme, palette.dark ? .dark : .light)
        .task(id: refreshToken) {
            guard !demo else { return }
            while !Task.isCancelled {
                let result = await Feed.shared.sample()
                if Task.isCancelled { break }
                board = result
                try? await Task.sleep(for: .seconds(max(3, seconds)))
            }
        }
        .onExitCommand {
            if selected != nil { selected = nil }
            else if search { closeSearch() }
            else { runningOnly = false }
        }
    }

    private func bar(_ ink: Ink, compact: Bool) -> some View {
        HStack(spacing: compact ? 10 : 17) {
            HStack(spacing: 6) {
                Fish(dark: ink.dark).frame(width: 42, height: 27)
                if !compact {
                    Text("GHOST_").font(.system(size: 16, weight: .black, design: .monospaced)).tracking(0.6)
                }
            }.accessibilityElement(children: .ignore).accessibilityLabel("GhostBoard")
            ForEach(SectionTab.allCases, id: \.self) { item in
                Button {
                    tab = item
                    selected = nil
                    runningOnly = false
                    closeSearch()
                } label: {
                    Text(item.rawValue).font(.system(size: 13, weight: item == tab ? .semibold : .regular))
                        .foregroundStyle(item == tab ? ink.text : ink.dim)
                        .frame(minWidth: 31, minHeight: 43)
                        .overlay(alignment: .bottom) {
                            if tab == item { Rectangle().fill(ink.signal).frame(height: 2) }
                        }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("tab-\(item.rawValue)")
            }
            Spacer(minLength: 0)
            HStack(spacing: compact ? 6 : 10) {
                icon("magnifyingglass", "搜索 ⌘F", selected: search, ink: ink) {
                    selected = nil
                    if search { closeSearch() } else { search = true }
                }.keyboardShortcut("f")
                icon(pinned ? "pin.fill" : "pin", pinned ? "取消置顶" : "窗口置顶", selected: pinned, ink: ink) {
                    pinned.toggle()
                }.keyboardShortcut("p", modifiers: [.command, .shift])
                icon("gearshape", "显示设置", selected: showSettings, ink: ink) { showSettings.toggle() }
                    .popover(isPresented: $showSettings, arrowEdge: .bottom) {
                        preferences(ink)
                    }
            }
        }.frame(height: 45)
    }

    private func preferences(_ ink: Ink) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("显示设置").font(.headline)
            Picker("外观", selection: $theme) {
                Text("黑绿").tag("dark")
                Text("纯白").tag("light")
                Text("系统").tag("system")
            }.pickerStyle(.segmented)
            Picker("自动刷新", selection: $seconds) {
                ForEach([3,8,15,30], id: \.self) { Text("\($0) 秒").tag($0) }
            }.onChange(of: seconds) { refreshToken += 1 }
            Toggle("窗口置顶", isOn: $pinned).toggleStyle(.checkbox)
            divider(ink)
            Text("只读本机数据 · 不上传会话").foregroundStyle(ink.dim).font(.caption)
            Text("会话显示最近 24 小时与仍在进行的任务。历史按工具读取最近记录。")
                .fixedSize(horizontal: false, vertical: true).font(.caption).foregroundStyle(ink.dim)
        }.padding(18).frame(width: 280).foregroundStyle(ink.text).background(ink.paper)
          .environment(\.colorScheme, ink.dark ? .dark : .light)
    }

    private func closeSearch() {
        search = false
        query = ""
        focused = false
        runningOnly = false
    }

    @ViewBuilder private func list(_ ink: Ink, compact: Bool) -> some View {
        let rows = items
        let groups = Dictionary(grouping: rows.filter { !$0.workspace.root.isEmpty }, by: \.workspace.root)
        let roots = groups.keys.sorted {
            (groups[$0]?.map(\.session.updated).max() ?? .distantPast) >
            (groups[$1]?.map(\.session.updated).max() ?? .distantPast)
        }
        if search {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(ink.dim)
                TextField("任务、工具、仓库、分支、环境或端口", text: $query)
                    .textFieldStyle(.plain).focused($focused).onAppear { focused = true }
                if tab != .history {
                    Toggle("仅活跃", isOn: $runningOnly)
                        .font(.system(size: 12)).toggleStyle(.checkbox).fixedSize()
                        .help("仅显示运行中和等待中的会话")
                }
                icon("xmark.circle.fill", "结束搜索", ink: ink, action: closeSearch)
            }.frame(height: 44)
        } else if tab != .sessions {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(tab.title).font(.system(size: 22, weight: .bold))
                Text(String(format: "%02d", tab == .resources ? roots.count : rows.count))
                    .font(.system(size: 16, weight: .medium, design: .monospaced)).foregroundStyle(ink.dim)
                Spacer()
            }.frame(height: 55)
        }
        if tab == .resources {
            divider(ink)
            if roots.isEmpty { empty(ink) }
            else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(roots, id: \.self) { root in
                            if let group = groups[root], let first = group.first {
                                ResourceRow(row: first, group: group, ink: ink) { selected = $0 }
                                divider(ink)
                            }
                        }
                    }
                }
            }
        } else {
            if !compact {
                TableHead(ink: ink, history: tab == .history)
                divider(ink)
            } else if search || tab == .history { divider(ink) }
            if rows.isEmpty { empty(ink) }
            else if exportDark != nil {
                VStack(spacing: 0) {
                    ForEach(rows) { item in line(item, ink: ink, compact: compact) }
                    Spacer(minLength: 0)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { item in line(item, ink: ink, compact: compact) }
                    }
                }.id(tab)
            }
        }
    }

    private func line(_ row: Entry, ink: Ink, compact: Bool) -> some View {
        VStack(spacing: 0) {
            SessionRow(row: row, compact: compact, ink: ink, now: board?.timestamp ?? Date()) { selected = row.id }
            divider(ink)
        }
    }

    private func empty(_ ink: Ink) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.stack").font(.title2)
            if !query.isEmpty || runningOnly {
                Text("没有符合条件的会话")
                Button("清除筛选") { closeSearch(); runningOnly = false }.buttonStyle(.plain).underline()
            } else if tab != .history && board?.entries.isEmpty == false {
                Text(tab == .resources ? "暂无近期工作目录" : "近 24 小时没有会话")
                Button("查看历史") { tab = .history }.buttonStyle(.plain).underline()
            } else {
                Text("没有读取到本机会话").font(.headline)
                Text("请确认当前用户下有可读取的 Codex、Claude Code 或 Cursor 记录。")
                    .font(.caption).multilineTextAlignment(.center)
            }
        }.foregroundStyle(ink.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func footer(_ ink: Ink) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(ink.signal)
            Text(demo ? "演示数据" : "本机 · 只读")
            Spacer()
            if let board {
                Text("更新于 \(board.timestamp.formatted(date: .omitted, time: .standard))")
                    .monospacedDigit()
            }
            if !demo {
                icon("arrow.clockwise", "刷新 ⌘R", ink: ink) { refreshToken += 1 }.keyboardShortcut("r")
            }
        }.font(.system(size: 11)).foregroundStyle(ink.dim).frame(height: 32)
    }
}

func divider(_ ink: Ink) -> some View { Rectangle().fill(ink.rule).frame(height: 1) }

@MainActor func icon(_ system: String, _ title: String, selected: Bool = false, ink: Ink,
          action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: system).font(.system(size: 14, weight: .medium))
            .foregroundStyle(selected ? ink.signal : ink.text)
            .frame(width: 24, height: 25).contentShape(Rectangle())
    }.buttonStyle(.plain).help(title).accessibilityLabel(title)
}
