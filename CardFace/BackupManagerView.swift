import SwiftUI
import UniformTypeIdentifiers

private struct PendingMappedRestore: Identifiable {
    let id = UUID()
    let entry: BackupEntry
    let snapshot: String?
    let card: WalletCard
}

private struct BackupThumbnailView: View {
    let entry: BackupEntry
    @ObservedObject var service: WalletService
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.secondary.opacity(0.12))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .task(id: entry.id) {
            image = await service.backupThumbnail(for: entry)
        }
    }
}

private struct BackupAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var actionTitle: String?
    var destructive = false
    var action: (() -> Void)?

    init(title: String, message: String, actionTitle: String? = nil,
         destructive: Bool = false, action: (() -> Void)? = nil) {
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.destructive = destructive
        self.action = action
    }

    static func message(_ title: String, _ message: String) -> BackupAlert {
        BackupAlert(title: title, message: message, actionTitle: nil)
    }

    static func confirm(_ title: String, _ message: String,
                        _ actionTitle: String,
                        action: @escaping () -> Void) -> BackupAlert {
        BackupAlert(title: title, message: message, actionTitle: actionTitle,
                    destructive: true, action: action)
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct BackupManagerView: View {
    @ObservedObject var service: WalletService

    @State private var backups: [BackupEntry] = []
    @State private var isWorking = false
    @State private var alert: BackupAlert?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var exportDocument: BackupDocument?
    @State private var totalBackupBytes: Int64 = 0
    @State private var searchText = ""

    private var visibleBackups: [BackupEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return backups }
        return backups.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || ($0.cardID?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        List {
            listSections
        }
        .navigationTitle("备份管理")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "搜索备份卡名")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("导出全部备份") { exportAll() }
                        .disabled(backups.isEmpty || isWorking)
                    Button("导入备份") { showImporter = true }
                        .disabled(isWorking)
                    Button("重新扫描卡片") { rescan() }
                        .disabled(isWorking)
                    Button("还原全部原始卡面") {
                        alert = .confirm(
                            "还原全部原始卡面？",
                            "将把每张卡的本地卡面还原为 App 沙盒里的原始备份。需要强制退出 Wallet 才会刷新。",
                            "还原全部"
                        ) { restoreAll() }
                    }
                    .disabled(backups.filter { $0.cardID != nil }.isEmpty || isWorking)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear {
            reload()
            if service.cards.isEmpty {
                Task {
                    await service.scanAsync()
                    reload()
                }
            }
        }
        .refreshable { reload() }
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: .data,
            defaultFilename: "CardFace-Backups.cardfacebackup"
        ) { result in
            switch result {
            case .success:
                alert = BackupAlert(title: "已导出", message: "备份文件已保存。")
            case .failure(let error):
                alert = BackupAlert(title: "导出失败", message: error.localizedDescription)
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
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
                ProgressView("正在处理…")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    @ViewBuilder
    private var listSections: some View {
        if backups.isEmpty {
            Section {
                ContentUnavailableView(
                    "还没有备份",
                    systemImage: "externaldrive",
                    description: Text("在卡片详情里应用一次卡面，会自动把原卡面备份到这里。")
                )
            }
        } else {
            storageSection
            backupSection
            if visibleBackups.isEmpty {
                Section {
                    ContentUnavailableView(
                        "没有匹配的备份",
                        systemImage: "magnifyingglass",
                        description: Text("换个搜索词试试。")
                    )
                }
            }
        }
    }

    private var storageSection: some View {
        Section("存储") {
            LabeledContent(
                "备份总占用",
                value: ByteCountFormatter.string(fromByteCount: totalBackupBytes,
                                                 countStyle: .file)
            )
            Button("清理旧快照（保留最近 3 份）") {
                alert = .confirm(
                    "清理旧快照？",
                    "每张卡只保留最近 3 份快照，原始备份永远不会删除。",
                    "清理旧快照"
                ) { prune(keep: 3) }
            }
            .disabled(isWorking || backups.allSatisfy { $0.versions.count <= 3 })
            Button("清理全部历史快照", role: .destructive) {
                alert = .confirm(
                    "清理全部历史快照？",
                    "会删除所有历史快照，只保留每张卡的原始备份。此操作无法撤销。",
                    "清理全部快照"
                ) { prune(keep: 0) }
            }
            .disabled(isWorking || backups.allSatisfy { $0.versions.isEmpty })
        }
    }

    private var backupSection: some View {
        Section {
            ForEach(visibleBackups) { entry in
                row(entry)
            }
        } footer: {
            Text("备份只包含卡面图片，不包含支付凭证、余额或卡号。导出文件请妥善保管。")
        }
    }

    @ViewBuilder
    private func row(_ entry: BackupEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            BackupThumbnailView(entry: entry, service: service)
                .frame(width: 86, height: 54)
            VStack(alignment: .leading, spacing: 6) {
            Text(entry.name).font(.headline)
            Text("\(entry.fileCount) 个原始文件 · \(ByteCountFormatter.string(fromByteCount: Int64(entry.totalSize), countStyle: .file))")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !entry.versions.isEmpty {
                Text("\(entry.versions.count) 份历史快照 · 总占用 \(ByteCountFormatter.string(fromByteCount: Int64(entry.totalSizeWithVersions), countStyle: .file))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let modified = entry.modified {
                Text(modified.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if !entry.isMatched {
                Text("未匹配当前扫描列表；请选择这张备份对应的现有卡片再还原。")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
            HStack(spacing: 12) {
                if entry.isMatched {
                    Button("还原原卡面") {
                        alert = .confirm(
                            "确认还原原卡面？",
                            "将把「\(entry.name)」的原始备份写入当前卡面，覆盖当前显示。还原前会自动保存当前卡面。",
                            "确认还原"
                        ) { restore(entry) }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isWorking)
                } else {
                    Menu {
                        ForEach(service.cards.filter { !$0.isDynamicCard }) { card in
                            Button(card.name) {
                                alert = .confirm(
                                    "确认还原到这张卡？",
                                    "将把「\(entry.name)」的原始备份还原到「\(card.name)」，覆盖当前卡面。还原前会自动保存当前卡面。",
                                    "确认还原"
                                ) { restoreBackup(entry, snapshot: nil, to: card) }
                            }
                        }
                    } label: {
                        Label("选择对应卡片还原", systemImage: "arrow.triangle.branch")
                    }
                    .disabled(isWorking || service.cards.isEmpty)
                }
                Button("删除备份", role: .destructive) {
                    alert = .confirm(
                        "删除这个备份？",
                        "删除后无法从 App 内还原这张卡的原始卡面；已应用的卡面不会自动改变。",
                        "删除备份"
                    ) { deleteEntry(entry) }
                }
                .buttonStyle(.bordered)
                .disabled(isWorking)
            }
            .padding(.top, 2)

            if !entry.versions.isEmpty {
                DisclosureGroup("历史快照（\(entry.versions.count)）") {
                    ForEach(entry.versions) { version in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(version.modified?.formatted(date: .abbreviated, time: .shortened) ?? version.id)
                                    .font(.subheadline)
                                Text("\(version.fileCount) 个文件 · \(ByteCountFormatter.string(fromByteCount: Int64(version.totalSize), countStyle: .file))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if entry.isMatched {
                                Button("还原") {
                                    alert = .confirm(
                                        "确认还原这个快照？",
                                        "将把「\(entry.name)」的快照「\(version.id)」写入当前卡面，覆盖当前显示。还原前会自动保存当前卡面。",
                                        "确认还原"
                                    ) { restoreSnapshot(entry, version) }
                                }
                                .buttonStyle(.bordered)
                                .disabled(isWorking)
                            } else {
                                Menu {
                                    ForEach(service.cards.filter { !$0.isDynamicCard }) { card in
                                        Button(card.name) {
                                            alert = .confirm(
                                                "确认还原到这张卡？",
                                                "将把「\(entry.name)」的快照「\(version.id)」还原到「\(card.name)」，覆盖当前卡面。还原前会自动保存当前卡面。",
                                                "确认还原"
                                            ) { restoreBackup(entry, snapshot: version.id, to: card) }
                                        }
                                    }
                                } label: {
                                    Label("选择卡片", systemImage: "arrow.triangle.branch")
                                }
                                .disabled(isWorking || service.cards.isEmpty)
                            }
                            Button("删除", role: .destructive) {
                                alert = .confirm(
                                    "删除这个快照？",
                                    "删除后无法再还原到这个历史版本。",
                                    "删除快照"
                                ) { deleteSnapshot(entry, version) }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isWorking)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .font(.subheadline)
            }
        }
        }
        .padding(.vertical, 4)
    }

    private func restore(_ entry: BackupEntry) {
        guard let cardID = entry.cardID else {
            alert = BackupAlert(title: "还不能还原", message: "请先在主列表扫描卡片。")
            return
        }
        isWorking = true
        Task {
            let outcome = await service.restore(cardID: cardID)
            isWorking = false
            alert = BackupAlert(
                title: outcome.ok ? "已还原" : "还原失败",
                message: outcome.ok ? outcome.message + "。请强制退出 Wallet 后重新打开。" : outcome.message
            )
            reload()
        }
    }

    private func restoreAll() {
        let entries = backups.filter { $0.cardID != nil }
        guard !entries.isEmpty else { return }
        isWorking = true
        Task {
            var success = 0
            var failures: [String] = []
            for entry in entries {
                guard let cardID = entry.cardID else { continue }
                let outcome = await service.restore(cardID: cardID)
                if outcome.ok {
                    success += 1
                } else {
                    failures.append("\(entry.name)：\(outcome.message)")
                }
            }
            isWorking = false
            if failures.isEmpty {
                alert = BackupAlert(
                    title: "已还原全部",
                    message: "\(success) 张卡已恢复原始卡面。请强制退出 Wallet 后重新打开。"
                )
            } else {
                alert = BackupAlert(
                    title: "部分失败",
                    message: "成功 \(success) 张，失败 \(failures.count) 张：\n" + failures.joined(separator: "\n")
                )
            }
            reload()
        }
    }

    private func restoreSnapshot(_ entry: BackupEntry, _ version: BackupVersion) {
        guard let cardID = entry.cardID else {
            alert = BackupAlert(title: "还不能还原", message: "请先在主列表扫描卡片。")
            return
        }
        isWorking = true
        Task {
            let outcome = await service.restoreSnapshot(cardID: cardID, snapshot: version.id)
            isWorking = false
            alert = BackupAlert(
                title: outcome.ok ? "已还原快照" : "还原失败",
                message: outcome.ok ? outcome.message + "。请强制退出 Wallet 后重新打开。" : outcome.message
            )
            reload()
        }
    }

    private func restoreBackup(_ entry: BackupEntry, snapshot: String?, to card: WalletCard) {
        isWorking = true
        Task {
            let outcome = await service.restoreBackup(entry, snapshot: snapshot, to: card)
            isWorking = false
            alert = BackupAlert(
                title: outcome.ok ? "已还原" : "还原失败",
                message: outcome.ok ? outcome.message + "。请强制退出 Wallet 后重新打开。" : outcome.message
            )
            reload()
        }
    }

    private func deleteEntry(_ entry: BackupEntry) {
        if service.deleteBackup(entry) {
            reload()
        } else {
            alert = BackupAlert(title: "删除失败", message: "无法删除这个备份目录。")
        }
    }

    private func deleteSnapshot(_ entry: BackupEntry, _ version: BackupVersion) {
        if service.deleteSnapshot(entry, version: version) {
            reload()
        } else {
            alert = BackupAlert(title: "删除失败", message: "无法删除这个快照目录。")
        }
    }

    private func reload() {
        backups = service.loadBackups()
        totalBackupBytes = backups.reduce(0) { $0 + Int64($1.totalSizeWithVersions) }
    }

    private func rescan() {
        isWorking = true
        Task {
            await service.scanAsync()
            isWorking = false
            reload()
        }
    }

    private func prune(keep: Int) {
        isWorking = true
        let result = service.pruneSnapshots(keep: keep)
        isWorking = false
        reload()
        let freed = ByteCountFormatter.string(fromByteCount: result.freed, countStyle: .file)
        alert = BackupAlert(
            title: "已清理",
            message: "删除 \(result.removed) 份快照，释放 \(freed)。原始备份未改动。"
        )
    }

    private func exportAll() {
        guard let data = service.exportBackupsData() else {
            alert = BackupAlert(title: "没有可导出的备份", message: "先应用一次卡面生成原始备份。")
            return
        }
        exportDocument = BackupDocument(data: data)
        showExporter = true
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                alert = BackupAlert(title: "导入失败", message: "无法读取这个文件。")
                return
            }
            let (ok, message) = service.importBackupsData(data)
            alert = BackupAlert(title: ok ? "导入完成" : "导入失败", message: message)
            reload()
        case .failure(let error):
            alert = BackupAlert(title: "导入失败", message: error.localizedDescription)
        }
    }
}
