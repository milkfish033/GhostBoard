import SwiftUI
import BoardCore

struct Detail: View {
    let entry: Entry
    let board: Board
    let ink: Ink
    let back: () -> Void

    var body: some View {
        let s = entry.session
        let w = entry.workspace
        let shared = board.sharing(entry)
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
                    divider(ink)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 14, alignment: .leading)],
                              alignment: .leading, spacing: 14) {
                        field(w.childCandidate ? "子仓库 · 待确认" : "仓库", w.repo ?? "未识别")
                        field("当前分支", w.branch ?? "未识别")
                        field("环境标签", w.environment ?? "未知")
                        field("HEAD", w.head ?? "—")
                        field("会话记录分支", s.branchHint ?? "—")
                        field("环境来源", w.envSource ?? "未检测到配置")
                    }
                    field(w.isWorktree ? "工作目录 · 独立工作树" : "工作目录", s.cwd.isEmpty ? "未记录" : shortPath(s.cwd))
                    if w.childCandidate {
                        field("目录下唯一的子仓库 · 未确认会话归属", shortPath(w.root))
                    }
                    if entry.branchChanged {
                        Label("当前分支与会话记录不同", systemImage: "exclamationmark.triangle")
                            .font(.system(size: 12, weight: .medium))
                    }
                    divider(ink)
                    field("工作目录监听端口", w.ports.isEmpty ? "未发现" : w.ports.map { ":\($0)" }.joined(separator: "  "))
                    if !w.ports.isEmpty {
                        Text("端口按进程工作目录匹配，无法确认由哪个会话启动。").font(.caption).foregroundStyle(ink.dim)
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
                    divider(ink)
                    field("会话标识", s.id)
                    if let started = s.started {
                        field("最近一轮开始", started.formatted(date: .abbreviated, time: .standard))
                    }
                    Text("状态来自本机记录。环境标签仅表示配置或标注，实际服务环境未验证。")
                        .font(.caption).foregroundStyle(ink.dim)
                }.padding(.bottom, 16).padding(.trailing, 6)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(ink.dim)
            Text(verbatim: value).font(.system(size: 12, weight: .medium, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
