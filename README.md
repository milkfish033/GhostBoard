# GhostBoard

一扇可以置顶的 macOS 小窗。把 Codex、Claude Code 和 Cursor 的本机会话放在一起，对照任务、工作目录、Git 分支、环境标签和端口。只读、离线，无需账号或 API Key。

A small, read-only macOS window for local coding sessions. No server, telemetry, or third-party packages. Built with SwiftUI, AppKit and system SQLite.

| 黑绿 | 纯白 |
| --- | --- |
| ![黑绿界面](docs/dark.png) | ![纯白界面](docs/light.png) |

截图使用内置的虚构演示数据。

## 从源码运行

需要 macOS 14 或更高版本和带 Swift 6 的 Xcode 或命令行工具。以下命令在本机编译并进行临时签名。

```sh
git clone https://github.com/milkfish033/GhostBoard.git
cd GhostBoard
swift test
bash scripts/build-app.sh
open dist/GhostBoard.app
```

可以把生成的 GhostBoard.app 拖进「应用程序」。首次读取桌面、文稿等位置时，macOS 可能询问是否允许访问。拒绝时相关字段可能显示未知。

- `swift run GhostBoard` 启动看板。
- `swift run GhostBoard --demo` 只看虚构示例，不读取本机会话。
- `swift run GhostBoard --check` 只打印各来源的汇总数量，便于排查数据是否可读。

## 看板怎么读

**会话**显示最近 24 小时和仍在进行的任务。在搜索栏勾选「仅活跃」，可以只看运行中、等待中的会话。点击行查看会话目录、当前分支、会话记录分支、HEAD、环境来源和同目录的其他会话。更新时间表示最近一次观察到的活动。

**资源**按近期工作目录分组。展开可查看关联会话及本机 TCP 监听端口。端口取决于本用户进程的工作目录，仅能说明与该工作区有关。权限限制、容器和代理会造成遗漏。多个会话共享目录不代表一定冲突。

**历史**按时间展示近期索引，每个工具最多 60 条。使用 ⌘F 按任务、仓库、工具、分支、环境或端口搜索，多个词用空格分隔。⌘R 立即刷新，⇧⌘P 切换置顶。齿轮菜单可设置外观和刷新间隔，默认 8 秒。缩窄窗口时仓库、分支和环境会合并到第二行。

## 读取范围与局限

| 来源 | 本地文件及信号 |
| --- | --- |
| Codex | `~/.codex/state_*.sqlite` 中未归档的主会话，支持进程变量 CODEX_HOME。优先显示名称，缺失时截取标题首行。读取 sessions 下对应日志的有限尾部，识别最近活动、结束、等待和中断事件。 |
| Claude Code | `~/.claude/projects` 下的会话日志首尾，读取会话标题、目录、分支和明确的结束或错误信号。 |
| Cursor | 本机 Cursor User 目录下的全局或工作区会话索引、`~/.cursor/projects` 下的会话尾部。使用明确的等待或结束标记。没有本地目录的会话无法关联 Git。 |
| Git | 从目录向上查找 .git，读取 HEAD、引用及关联工作树信息。若会话目录本身不在仓库内，只在小型项目目录下检查一层。唯一的子仓库用 ↳ 标示为候选，有多个时不代选。 |
| 环境 | 仅识别工作目录或仓库根目录 .env.local、.env 中的常用环境名。键包括 APP_ENV、VITE_APP_ENV、NEXT_PUBLIC_APP_ENV、ENVIRONMENT、NODE_ENV、RAILS_ENV。详情显示来源。 |

环境名是配置线索，无法证明请求实际到达的服务器。可选的本机标签文件为 `~/.config/ghostboard/environments.json`。使用会话标识、绝对目录或仓库根目录作为键，按此顺序匹配。只填简短的环境名，不要填密码、密钥或连接串。

```json
{
  "/example/app": "TEST",
  "codex:example-session-id": "UAT"
}
```

各工具的本地记录格式会变动，读取有大小和数量限制。状态是基于事件的估计。「已完成」表示最近一轮已结束，不表示测试通过或部署成功。Claude Code 和 Cursor 缺少可靠运行信号时会显示未知。不会从分支名猜测生产环境。

## 隐私和贡献

会话标题、目录和分支可能包含私密信息，请勿直接分享真实窗口截图。本应用只在本机解析记录，不发送网络请求、不写回开发工具或仓库、不切换分支和端口。外观、置顶和刷新偏好使用 macOS 应用设置保存。测试使用临时合成数据。提交问题时请先替换真实项目名和路径。

源代码、像素图标和打包脚本采用 [MIT 许可证](LICENSE)。欢迎提交改进及合成测试用例。
