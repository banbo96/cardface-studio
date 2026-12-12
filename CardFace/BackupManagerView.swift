import SwiftUI
import UniformTypeIdentifiers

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
    @State private var alert: AlertItem?
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var exportDocument: BackupDocument?
    @State private var confirmRestoreAll = false
    @State private var pendingDelete: BackupEntry?
    @State private var pendingVersionDelete: (entry: BackupEntry, version: BackupVersion)?

    var body: some View {
        List {
            if backups.isEmpty {
                Section {
                    ContentUnavailableView(
                        "还没有备份",
                        systemImage: "externaldrive",
                        description: Text("在卡片详情里应用一次卡面，会自动把原卡面备份到这里。")
                    )
                }
            } else {
                Section {
                    ForEach(backups) { entry in
                        row(entry)
                    }
                } footer: {
                    Text("备份只包含卡面图片，不包含支付凭证、余额或卡号。导出文件请妥善保管。")
                }
            }
        }
        .navigationTitle("备份管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("导出全部备份") { exportAll() }
                        .disabled(backups.isEmpty || isWorking)
                    Button("导入备份") { showImporter = true }
                        .disabled(isWorking)
                    Button("还原全部原始卡面") { confirmRestoreAll = true }
                        .disabled(backups.filter { $0.cardID != nil }.isEmpty || isWorking)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear { backups = service.loadBackups() }
        .refreshable { backups = service.loadBackups() }
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: .data,
            defaultFilename: "CardFace-Backups.cardfacebackup"
        ) { result in
            switch result {
            case .success:
                alert = AlertItem(title: "已导出", message: "备份文件已保存。")
            case .failure(let error):
                alert = AlertItem(title: "导出失败", message: error.localizedDescription)
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .confirmationDialog(
            "还原全部原始卡面？",
            isPresented: $confirmRestoreAll
        ) {
            Button("还原全部", role: .destructive) { restoreAll() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将把每张卡的本地卡面还原为 App 沙盒里的原始备份。需要强制退出 Wallet 才会刷新。")
        }
        .confirmationDialog(
            "删除这个备份？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            )
        ) {
            Button("删除备份", role: .destructive) { deletePending() }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("删除后无法从 App 内还原这张卡的原始卡面；已应用的卡面不会自动改变。")
        }
        .confirmationDialog(
            "删除这个快照？",
            isPresented: Binding(
                get: { pendingVersionDelete != nil },
                set: { if !$0 { pendingVersionDelete = nil } }
            )
        ) {
            Button("删除快照", role: .destructive) { deletePendingVersion() }
            Button("取消", role: .cancel) { pendingVersionDelete = nil }
        } message: {
            Text("删除后无法再还原到这个历史版本。")
        }
        .alert(item: $alert) { item in
            Alert(title: Text(item.title), message: Text(item.message), dismissButton: .default(Text("好")))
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
    private func row(_ entry: BackupEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.name).font(.headline)
            Text("\(entry.fileCount) 个文件 · \(ByteCountFormatter.string(fromByteCount: Int64(entry.totalSize), countStyle: .file))")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let modified = entry.modified {
                Text(modified.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if entry.cardID == nil {
                Text("先在主列表扫描到这张卡，才能一键还原。")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
            HStack(spacing: 12) {
                Button("还原原卡面") { restore(entry) }
                    .buttonStyle(.bordered)
                    .disabled(entry.cardID == nil || isWorking)
                Button("删除备份", role: .destructive) { pendingDelete = entry }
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
                            Button("还原") { restoreSnapshot(entry, version) }
                                .buttonStyle(.bordered)
                                .disabled(entry.cardID == nil || isWorking)
                            Button("删除", role: .destructive) {
                                pendingVersionDelete = (entry, version)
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
        .padding(.vertical, 4)
    }

    private func restore(_ entry: BackupEntry) {
        guard let cardID = entry.cardID else {
            alert = AlertItem(title: "还不能还原", message: "请先在主列表扫描卡片。")
            return
        }
        isWorking = true
        Task {
            let (ok, message) = await service.restore(cardID: cardID)
            isWorking = false
            alert = AlertItem(
                title: ok ? "已还原" : "还原失败",
                message: ok ? message + "。请强制退出 Wallet 后重新打开。" : message
            )
            backups = service.loadBackups()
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
                let (ok, message) = await service.restore(cardID: cardID)
                if ok {
                    success += 1
                } else {
                    failures.append("\(entry.name)：\(message)")
                }
            }
            isWorking = false
            if failures.isEmpty {
                alert = AlertItem(
                    title: "已还原全部",
                    message: "\(success) 张卡已恢复原始卡面。请强制退出 Wallet 后重新打开。"
                )
            } else {
                alert = AlertItem(
                    title: "部分失败",
                    message: "成功 \(success) 张，失败 \(failures.count) 张：\n" + failures.joined(separator: "\n")
                )
            }
            backups = service.loadBackups()
        }
    }

    private func restoreSnapshot(_ entry: BackupEntry, _ version: BackupVersion) {
        guard let cardID = entry.cardID else {
            alert = AlertItem(title: "还不能还原", message: "请先在主列表扫描卡片。")
            return
        }
        isWorking = true
        Task {
            let (ok, message) = await service.restoreSnapshot(cardID: cardID, snapshot: version.id)
            isWorking = false
            alert = AlertItem(
                title: ok ? "已还原快照" : "还原失败",
                message: ok ? message + "。请强制退出 Wallet 后重新打开。" : message
            )
            backups = service.loadBackups()
        }
    }

    private func deletePending() {
        guard let entry = pendingDelete else { return }
        pendingDelete = nil
        if service.deleteBackup(entry) {
            backups = service.loadBackups()
        } else {
            alert = AlertItem(title: "删除失败", message: "无法删除这个备份目录。")
        }
    }

    private func deletePendingVersion() {
        guard let pending = pendingVersionDelete else { return }
        pendingVersionDelete = nil
        if service.deleteSnapshot(pending.entry, version: pending.version) {
            backups = service.loadBackups()
        } else {
            alert = AlertItem(title: "删除失败", message: "无法删除这个快照目录。")
        }
    }

    private func exportAll() {
        guard let data = service.exportBackupsData() else {
            alert = AlertItem(title: "没有可导出的备份", message: "先应用一次卡面生成原始备份。")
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
                alert = AlertItem(title: "导入失败", message: "无法读取这个文件。")
                return
            }
            let (ok, message) = service.importBackupsData(data)
            alert = AlertItem(title: ok ? "导入完成" : "导入失败", message: message)
            backups = service.loadBackups()
        case .failure(let error):
            alert = AlertItem(title: "导入失败", message: error.localizedDescription)
        }
    }
}
