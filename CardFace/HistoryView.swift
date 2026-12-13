import SwiftUI

struct HistoryView: View {
    @ObservedObject var service: WalletService
    @State private var alert: AlertItem?
    @State private var isWorking = false

    var body: some View {
        List {
            if service.history.isEmpty {
                ContentUnavailableView(
                    "还没有更换记录",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("应用或还原卡面后，这里会记录时间、卡名、操作和对应快照。")
                )
            } else {
                ForEach(service.history) { record in
                    row(record)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                alert = AlertItem(
                                    title: "删除这条记录？",
                                    message: "只删除记录，不影响备份、快照或当前卡面。",
                                    actionTitle: "删除",
                                    destructive: true,
                                    action: { service.deleteHistory(record) }
                                )
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }
            }
        }
        .navigationTitle("更换记录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("清空", role: .destructive) {
                    alert = AlertItem(
                        title: "清空更换记录？",
                        message: "只删除记录，不会删除备份或快照。",
                        actionTitle: "清空",
                        destructive: true,
                        action: { service.clearHistory() }
                    )
                }
                .disabled(service.history.isEmpty || isWorking)
            }
        }
        .alert(item: $alert) { item in
            if let action = item.action, let actionTitle = item.actionTitle {
                if item.destructive {
                    return Alert(
                        title: Text(item.title),
                        message: Text(item.message),
                        primaryButton: .destructive(Text(actionTitle), action: action),
                        secondaryButton: .cancel(Text("取消"))
                    )
                }
                return Alert(
                    title: Text(item.title),
                    message: Text(item.message),
                    primaryButton: .default(Text(actionTitle), action: action),
                    secondaryButton: .cancel(Text("取消"))
                )
            }
            return Alert(title: Text(item.title), message: Text(item.message),
                         dismissButton: .default(Text("好")))
        }
        .overlay {
            if isWorking {
                ProgressView("正在还原…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    @ViewBuilder
    private func row(_ record: ChangeRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(record.cardName).font(.headline)
                Spacer()
                Text(record.ok ? "成功" : "失败")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(record.ok ? .green : .red)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((record.ok ? Color.green : Color.red).opacity(0.12))
                    .clipShape(Capsule())
            }
            Text(record.action).font(.subheadline)
            Text(AppFormat.dateTime(record.date))
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let message = record.message, !message.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let snapshot = record.snapshot, !snapshot.isEmpty {
                Button {
                    alert = AlertItem(
                        title: "还原到这个快照？",
                        message: "将把「\(record.cardName)」还原到 \(AppFormat.dateTime(record.date)) 的卡面。还原前会自动保存当前卡面。",
                        actionTitle: "确认还原",
                        destructive: true,
                        action: { restore(record) }
                    )
                } label: {
                    Label("还原到此快照", systemImage: "arrow.uturn.backward")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .disabled(isWorking)
            }
        }
        .padding(.vertical, 3)
    }

    private func restore(_ record: ChangeRecord) {
        guard let snapshot = record.snapshot, !snapshot.isEmpty else { return }
        isWorking = true
        Task {
            let outcome = await service.restoreSnapshot(cardID: record.cardID, snapshot: snapshot)
            isWorking = false
            alert = AlertItem(
                title: outcome.ok ? "已还原" : "还原失败",
                message: outcome.ok
                    ? outcome.message + "。请强制退出钱包 后重新打开。"
                    : outcome.message
            )
        }
    }
}
