import SwiftUI
import BoardCore

struct Detail: View {
    let entry: Entry
    let board: Board
    let ink: Ink
    let back: () -> Void

    var body: some View {
        let s = entry.session
        VStack(alignment: .leading, spacing: 0) {
            Button(action: back) {
                Label("返回列表", systemImage: "arrow.left").font(.system(size: 12))
            }.buttonStyle(.plain).foregroundStyle(ink.dim).padding(.vertical, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Glyph(id: entry.id).frame(width: 30, height: 30).foregroundStyle(ink.signal)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(s.title).font(.system(size: 18, weight: .bold)).textSelection(.enabled)
                            HStack(spacing: 12) {
                                Text(s.tool).font(.system(size: 12, design: .monospaced))
                                Status(activity: s.status, ink: ink)
                                Text(s.updated.formatted(date: .numeric, time: .shortened))
                                    .foregroundStyle(ink.dim).font(.caption)
                            }
                        }
                        Spacer()
                    }.padding(.vertical, 4)
                    ForEach(entry.repositories, id: \.first?.id) { group in
                        if let first = group.first {
                            divider(ink)
                            HStack {
                                Text(verbatim: first.workspace.repo ?? "未识别仓库")
                                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                                    .textSelection(.enabled)
                                if group.count > 1 {
                                    Text("\(group.count) 个工作目录").font(.caption).foregroundStyle(ink.dim)
                                }
                            }
                            ForEach(group) { location in
                                if location.id != first.id { divider(ink).opacity(0.5) }
                                workspace(location)
                            }
                        }
                    }
                    divider(ink)
                    field(s.tool == "Codex" ? "会话启动目录" : "会话记录目录",
                          s.cwd.isEmpty ? "未记录" : shortPath(s.cwd))
                    field("会话记录分支", s.branchHint ?? "—")
                    field("会话标识", s.id)
                    if let started = s.started {
                        field("最近一轮开始", started.formatted(date: .abbreviated, time: .standard))
                    }
                    Text("状态来自本机记录。环境标签仅表示配置或标注，实际服务环境未验证。")
                        .font(.caption).foregroundStyle(ink.dim)
                    if entry.locations.contains(where: { !$0.workspace.ports.isEmpty }) {
                        Text("端口按进程工作目录匹配，无法确认由哪个会话启动。").font(.caption).foregroundStyle(ink.dim)
                    }
                }.padding(.bottom, 16).padding(.trailing, 6)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func workspace(_ location: Location) -> some View {
        let w = location.workspace
        let shared = board.sharing(entry, at: w.root)
        let title = w.childCandidate ? "子仓库 · 待确认" : w.isWorktree ? "独立工作树" : "工作目录"
        field(title, w.root.isEmpty ? "未记录" : shortPath(w.root))
        if !w.childCandidate && !location.path.isEmpty && location.path != w.root {
            field("操作目录", shortPath(location.path))
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 14, alignment: .leading)],
                  alignment: .leading, spacing: 14) {
            field("当前分支", w.branch ?? "未识别")
            field("HEAD", w.head ?? "—")
            field("监听端口", w.ports.isEmpty ? "未发现" : w.ports.map { ":\($0)" }.joined(separator: "  "))
            field("环境标签", w.environment ?? "未知")
            field("环境来源", w.envSource ?? "未检测到配置")
            field("关联依据", location.evidence)
        }
        if location.branchChanged, let previous = location.branchHint {
            Label("当前分支与会话记录的 \(previous) 不同", systemImage: "exclamationmark.triangle")
                .font(.system(size: 12, weight: .medium))
        }
        if !shared.isEmpty {
            Text("同一目录的其他近期会话 · \(shared.count)").font(.system(size: 12, weight: .medium))
            ForEach(shared) { item in
                HStack {
                    Text(item.session.tool).foregroundStyle(ink.dim)
                    Text(item.session.title).lineLimit(1)
                    Spacer()
                    Status(activity: item.session.status, ink: ink)
                }.font(.caption)
            }
        }
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(ink.dim)
            Text(verbatim: value).font(.system(size: 12, weight: .medium, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
