import SwiftUI
import BoardCore

extension Activity {
    var label: String {
        switch self {
        case .running: "运行中"
        case .waiting: "等待中"
        case .done: "已完成"
        case .idle: "空闲"
        case .stopped: "已停止"
        case .unknown: "未知"
        }
    }
    var icon: String {
        switch self {
        case .running: "chart.bar.fill"
        case .waiting: "hourglass"
        case .done: "checkmark"
        case .idle: "moon"
        case .stopped: "stop"
        case .unknown: "questionmark.circle"
        }
    }
}

struct Status: View {
    let activity: Activity
    let ink: Ink
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: activity.icon).font(.system(size: 10, weight: .bold))
            Text(activity.label).font(.system(size: 12, weight: .medium))
        }.foregroundStyle(activity == .running ? ink.signal : activity == .waiting ? ink.text : ink.dim)
    }
}

struct TableHead: View {
    let ink: Ink
    let history: Bool
    var body: some View {
        HStack(spacing: 12) {
            Text("任务").frame(maxWidth: .infinity, alignment: .leading)
            Text("仓库 / 分支").frame(width: 147, alignment: .leading)
            Text("环境").frame(width: 75, alignment: .leading)
            Text("状态").frame(width: 67, alignment: .leading)
            Text(history ? "时间" : "最近更新").frame(width: 58, alignment: .trailing)
        }.font(.system(size: 11)).foregroundStyle(ink.dim).padding(.horizontal, 4).frame(height: 29)
    }
}

struct SessionRow: View {
    let row: Entry
    let compact: Bool
    let ink: Ink
    let now: Date
    let action: () -> Void
    @State private var hover = false

    private var age: String {
        let gap = max(0, Int(now.timeIntervalSince(row.session.updated)))
        if gap < 60 { return "刚刚" }
        if gap < 3600 { return "\(gap/60)m" }
        if gap < 86400 { return "\(gap/3600)h" }
        if gap < 864000 { return "\(gap/86400)d" }
        return row.session.updated.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Glyph(id: row.id).foregroundStyle(ink.signal).frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: row.session.title).font(.system(size: 14, weight: .semibold))
                    if compact {
                        Text("\(row.session.tool) · \(row.name) / \(row.branch) · \(row.workspace.environment ?? "未知")")
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(ink.dim)
                    } else {
                        Text(row.session.tool).font(.system(size: 11, design: .monospaced)).foregroundStyle(ink.dim)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !compact {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.name).font(.system(size: 12, weight: .medium, design: .monospaced))
                        HStack(spacing: 4) {
                            Image(systemName: row.branchChanged ? "exclamationmark.triangle" : "arrow.triangle.branch")
                                .font(.system(size: 10))
                            Text(row.branch).font(.system(size: 11, design: .monospaced))
                        }.foregroundStyle(row.branchChanged ? ink.text : ink.dim)
                    }.frame(width: 147, alignment: .leading)
                    Text(row.workspace.environment ?? "未知")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(row.workspace.environment == nil ? ink.dim : ink.text)
                        .frame(width: 75, alignment: .leading)
                }
                Status(activity: row.session.status, ink: ink).frame(width: 67, alignment: .leading)
                if !compact {
                    Text(age).font(.system(size: 12, design: .monospaced)).foregroundStyle(ink.dim)
                        .frame(width: 58, alignment: .trailing)
                }
            }.lineLimit(1).padding(.horizontal, 4).frame(height: 60)
                .background(ink.text.opacity(hover ? 0.055 : 0)).contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
            .help("\(row.session.title)\n\(row.session.cwd)\n\(row.branch)")
    }
}

struct ResourceRow: View {
    let row: Entry
    let group: [Entry]
    let ink: Ink
    let select: (String) -> Void
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 12) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(row.name).font(.headline)
                        Text(shortPath(row.workspace.root)).truncationMode(.head)
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(ink.dim)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 5) {
                        Text("\(group.count) 个会话").font(.system(size: 12, weight: .medium))
                        Text(row.workspace.ports.isEmpty ? "未发现监听" : row.workspace.ports.map { ":\($0)" }.joined(separator: " "))
                            .foregroundStyle(row.workspace.ports.isEmpty ? ink.dim : ink.signal)
                            .font(.system(size: 11, design: .monospaced))
                    }.frame(maxWidth: 136, alignment: .trailing)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded {
                ForEach(group) { item in
                    Button { select(item.id) } label: {
                        HStack {
                            Text(item.session.tool).font(.caption).foregroundStyle(ink.dim)
                            Text(item.session.title)
                            Spacer()
                            Status(activity: item.session.status, ink: ink)
                        }.padding(.leading, 24).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.padding(.vertical, 13).lineLimit(1)
    }
}

func shortPath(_ path: String) -> String {
    let home = NSHomeDirectory()
    if path == home { return "~" }
    return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}
