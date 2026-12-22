import AppKit
import SwiftUI

struct HUDDiagnosticSection: View {
    @ObservedObject var session: HUDDiagnostics
    let titles: Bool

    var body: some View {
        Section {
            DisclosureGroup(
                isExpanded: Binding(
                    get: { session.sectionExpanded || session.running },
                    set: { session.sectionExpanded = $0 }
                )
            ) {
                Text("记录仅保存在本机，超过 24 小时的记录会在清理时删除。\(titles ? "会保存可读的工作标题和控件标签，可能含个人信息。" : "当前未开启窗口标题采集。") 开始后可从菜单栏停止。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    if session.running {
                        Button("提前停止") { session.stop() }
                        Button("标记误判") { session.markMistake() }
                    } else {
                        Button("记录接下来 15 分钟") { session.start(titles: titles) }
                    }
                }
                .disabled(session.busy)
                HStack {
                    Button("回放上一次") { session.loadLatest() }
                        .disabled(session.running)
                    if let file = session.file {
                        Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    }
                    Button("清空记录") { session.confirmRemoval = true }
                        .disabled(session.running)
                }
                .disabled(session.busy)
                if !session.status.isEmpty {
                    Text(session.status).font(.caption).foregroundStyle(.secondary)
                }
            } label: {
                HStack {
                    Text("开发者与诊断记录")
                    if session.running {
                        Text("记录中")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .alert("清空诊断记录？", isPresented: $session.confirmRemoval) {
            Button("取消", role: .cancel) { }
            Button("清空", role: .destructive) { if !session.running && !session.busy { session.removeAll() } }
        } message: {
            Text("将删除本机保存的诊断记录。")
        }
        .sheet(isPresented: Binding(
            get: { session.replay != nil },
            set: { if !$0 { session.replay = nil } }
        )) {
            if let replay = session.replay {
                HUDDiagnosticReplayView(replay: replay, index: $session.replayIndex)
            }
        }
    }
}

private struct HUDDiagnosticReplayView: View {
    let replay: HUDReplay
    @Environment(\.dismiss) private var dismiss
    @Binding var index: Int

    private func value(_ text: String) -> String { text.isEmpty ? "—" : text }
    private func time(_ ms: Int) -> String {
        String(format: "%02d:%02d.%03d", ms / 60000, (ms / 1000) % 60, ms % 1000)
    }

    private var changes: [Int] {
        replay.rows.indices.filter { i in
            guard i > 0 else { return true }
            let row = replay.rows[i], previous = replay.rows[i - 1]
            return row.event.kind != "sample" || row.event.app != previous.event.app ||
                row.event.window != previous.event.window || row.event.title != previous.event.title ||
                row.event.section != previous.event.section || row.event.status != previous.event.status ||
                row.event.role != previous.event.role || row.event.edited != previous.event.edited ||
                row.decision != previous.decision
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("诊断回放").font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
            }
            Text(replay.summary).foregroundStyle(.secondary)
            Text("回放差异包含规则与判断依据的变化，不代表误判次数。").font(.caption).foregroundStyle(.secondary)
            if replay.rows.isEmpty {
                Text("这次记录没有事件。").foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top, spacing: 16) {
                    List(selection: Binding<Int?>(get: { index }, set: { if let selected = $0 { index = selected } })) {
                        ForEach(Array(replay.rows.enumerated()), id: \.element.seq) { offset, row in
                            Text("\(time(row.event.ms))  \(value(row.event.app))")
                                .tag(offset)
                        }
                    }
                    .frame(width: 220)
                    let position = min(max(0, index), replay.rows.count - 1)
                    let row = replay.rows[position]
                    ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(time(row.event.ms)) · 事件 \(row.seq)").font(.headline)
                        Text("类型：\(value(row.event.kind))")
                        if let operation = row.event.operation, let target = row.event.target {
                            Text("切回操作 #\(operation) · 目标 #\(target)")
                        }
                        Text("应用：\(value(row.event.app))")
                        Text("窗口代号：\(value(row.event.window))")
                        Text("窗口标题：\(value(row.event.title))")
                        Text("位置：\(value(row.event.section))")
                        Text("控件角色：\(value(row.event.role))")
                        Text("编辑状态：\(row.event.edited ? "有未保存更改" : row.event.editKnown == true ? "无未保存更改" : "未知")")
                        Text("读取状态：\(value(row.event.status))")
                        if let titleStatus = row.event.titleStatus, !titleStatus.isEmpty {
                            Text("标题读取：\(titleStatus) · \(row.event.latencyMS) ms")
                        }
                        Divider()
                        Text("本次重算").font(.headline)
                        Text("任务：\(value(row.decision.task))")
                        if let evidence = row.decision.returnEvidence {
                            Text(evidence == "unsaved" ? "上次有未保存更改" :
                                 evidence == "history" ? "较早的位置 · 未确认返回意图" : "最近位置 · 未确认返回意图")
                            Text(verbatim:value(row.decision.returnPlace))
                        } else {
                            Text("暂无返回线索").foregroundStyle(.secondary)
                        }
                        Text("依据：\(value(row.decision.reason))")
                        Divider()
                        if replay.original[position].decision != row.decision {
                            Text("当时记录").font(.headline)
                            Text(verbatim: value(replay.original[position].decision.task))
                            Text(verbatim: value(replay.original[position].decision.returnPlace))
                            Divider()
                        }
                        Text("1.6.0 对照").font(.headline)
                        Text("任务：\(value(row.decision.baselineTask))")
                        Text("返回：\(value(row.decision.baselineReturn))")
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                HStack {
                    Button("上一个") { index -= 1 }.disabled(index == 0)
                    Button("下一个") { index += 1 }.disabled(index >= replay.rows.count - 1)
                    Button("上一个变化") {
                        if let previous = changes.last(where: { $0 < index }) { index = previous }
                    }.disabled(!changes.contains(where: { $0 < index }))
                    Button("下一个变化") {
                        if let next = changes.first(where: { $0 > index }) { index = next }
                    }.disabled(!changes.contains(where: { $0 > index }))
                    Spacer()
                    Text("\(index + 1) / \(replay.rows.count)").foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 680, minHeight: 480)
    }
}
