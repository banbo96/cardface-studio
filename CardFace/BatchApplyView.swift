import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct BatchApplyView: View {
    @ObservedObject var service: WalletService

    @State private var selected: Set<String> = []
    @State private var photoItem: PhotosPickerItem?
    @State private var selectedImage: UIImage?
    @State private var cropSource: UIImage?
    @State private var showCrop = false
    @State private var isWorking = false
    @State private var alert: AlertItem?
    @State private var confirmApply = false
    @State private var progressDone = 0
    @State private var progressTotal = 0
    @State private var batchTask: Task<Void, Never>?
    @State private var results: [BatchApplyResult] = []
    @State private var didRollBack = false
    @State private var cropAspect: CGFloat = 1536.0 / 969.0
    @State private var showFileImporter = false

    private var selectableCards: [WalletCard] {
        service.cards.filter { !$0.isDynamicCard }
    }
    private var bankCards: [WalletCard] { selectableCards.filter { !$0.isTransit } }
    private var transitCards: [WalletCard] { selectableCards.filter { $0.isTransit } }
    private var allSelected: Bool {
        !selectableCards.isEmpty && selectableCards.allSatisfy { selected.contains($0.id) }
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Text("已选 \(selected.count) 张")
                    Spacer()
                    Button(allSelected ? "全不选" : "全选") {
                        if allSelected {
                            selected.removeAll()
                        } else {
                            selected = Set(selectableCards.map { $0.id })
                        }
                    }
                    .disabled(isWorking)
                }
            }

            if !bankCards.isEmpty {
                Section("银行卡") {
                    ForEach(bankCards) { card in
                        selectionRow(card)
                    }
                }
            }

            if !transitCards.isEmpty {
                Section("交通卡") {
                    ForEach(transitCards) { card in
                        selectionRow(card)
                    }
                }
            }

            if service.cards.isEmpty {
                Section {
                    ContentUnavailableView(
                        "还没有卡片",
                        systemImage: "creditcard",
                        description: Text("先回主列表扫描 Wallet 卡片。")
                    )
                }
            }

            Section("图片") {
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Label("从相册选择图片", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.accentColor.opacity(0.12))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .disabled(isWorking)

                Button {
                    showFileImporter = true
                } label: {
                    Label("从文件 App 选择", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.secondary.opacity(0.10))
                        .foregroundStyle(.primary)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .disabled(isWorking)

                if let selectedImage {
                    Color.clear
                        .aspectRatio(1536.0 / 969.0, contentMode: .fit)
                        .overlay {
                            Image(uiImage: selectedImage)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
            }

            Section {
                Button {
                    confirmApply = true
                } label: {
                    Label("应用到 \(selected.count) 张卡", systemImage: "square.stack.3d.up.fill")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty || selectedImage == nil || isWorking)

                if isWorking {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(
                            value: progressTotal == 0 ? 0 : Double(progressDone),
                            total: Double(max(progressTotal, 1))
                        )
                        Text("正在处理 \(progressDone) / \(progressTotal)…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("取消剩余", role: .destructive) {
                            batchTask?.cancel()
                        }
                        .font(.caption)
                    }
                }

                if !results.isEmpty {
                    ForEach(results) { result in
                        HStack(spacing: 8) {
                            Image(systemName: result.ok && !result.rolledBack
                                  ? "checkmark.circle.fill"
                                  : (result.rolledBack ? "arrow.uturn.backward.circle.fill"
                                                       : "xmark.circle.fill"))
                                .foregroundStyle(result.ok && !result.rolledBack
                                                 ? .green : (result.rolledBack ? .orange : .red))
                            Text(result.name).font(.subheadline)
                            Spacer()
                            Text(result.rolledBack ? "已回滚" : (result.ok ? "成功" : "失败"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Text("每张卡会先备份当前卡面；任一张失败会自动回滚本次已成功的卡。完成后需要强制退出 Wallet 再重新打开。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("批量应用")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: photoItem) { _, item in loadPhoto(item) }
        .sheet(isPresented: $showCrop) {
            if let cropSource {
                CardPhotoCropView(image: cropSource, aspect: cropAspect) { cropped in
                    selectedImage = cropped
                }
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .confirmationDialog(
            "应用到 \(selected.count) 张卡？",
            isPresented: $confirmApply
        ) {
            Button("备份并应用") { runBatch() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将向选中的每张卡写入同一张卡面图。每张卡会先备份当前卡面；任一张失败会自动回滚本次已成功的卡。")
        }
        .alert(item: $alert) { item in
            Alert(title: Text(item.title), message: Text(item.message), dismissButton: .default(Text("好")))
        }
        .onDisappear { batchTask?.cancel() }
    }

    @ViewBuilder
    private func selectionRow(_ card: WalletCard) -> some View {
        Button {
            if selected.contains(card.id) {
                selected.remove(card.id)
            } else {
                selected.insert(card.id)
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.name).font(.subheadline.weight(.semibold))
                    Text(card.organization)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Badge(text: card.isTransit ? "交通卡" : "银行卡",
                              color: card.isTransit ? .green : .blue)
                        if card.hasBackup { Badge(text: "已备份", color: .orange) }
                    }
                }
                Spacer()
                Image(systemName: selected.contains(card.id)
                      ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected.contains(card.id) ? Color.accentColor : Color.secondary)
            }
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
    }

    private func loadPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                alert = AlertItem(title: "无法读取图片", message: "请换一张图片，或先把图片下载到相册。")
                return
            }
            await presentCrop(with: data)
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                alert = AlertItem(title: "无法读取文件", message: "请确认文件是图片，并重新选择。")
                return
            }
            isWorking = true
            Task {
                defer { isWorking = false }
                await presentCrop(with: data)
            }
        case .failure(let error):
            alert = AlertItem(title: "无法读取文件", message: error.localizedDescription)
        }
    }

    private func presentCrop(with data: Data) async {
        guard let image = ImageEngine.safeImageFromData(data, maxDimension: 2560) else {
            alert = AlertItem(title: "无法读取图片", message: "请换一张图片，或先把图片下载到相册。")
            return
        }
        if let first = service.cards.first(where: { selected.contains($0.id) }) {
            let sizes = await service.artSizes(cardID: first.id)
            cropAspect = sizes.threeX.width / max(sizes.threeX.height, 1)
        }
        cropSource = image
        showCrop = true
    }

    private func runBatch() {
        guard !selected.isEmpty, let image = selectedImage else { return }
        let cards = service.cards.filter { selected.contains($0.id) }
        guard !cards.isEmpty else { return }
        progressDone = 0
        progressTotal = cards.count
        results = []
        didRollBack = false
        isWorking = true
        batchTask = Task {
            let outcome = await service.applyBatch(cards: cards, image: image) { done, total in
                progressDone = done
                progressTotal = total
            }
            results = outcome.results
            didRollBack = outcome.rolledBack
            isWorking = false
            batchTask = nil

            if outcome.cancelled {
                alert = AlertItem(
                    title: "已取消",
                    message: outcome.rolledBack
                        ? "已停止剩余任务，并回滚本次已成功的卡。"
                        : "未写入任何卡。"
                )
            } else if outcome.results.allSatisfy({ $0.ok }) && !outcome.rolledBack {
                alert = AlertItem(
                    title: "已应用",
                    message: "\(outcome.results.count) 张卡已写入新卡面。请强制退出 Wallet 后重新打开。"
                )
            } else {
                let failures = outcome.results.filter { !$0.ok }
                var message = "成功 \(outcome.results.filter { $0.ok }.count) 张，失败 \(failures.count) 张。"
                if outcome.rolledBack {
                    message += "\n已自动回滚本次已成功的卡，所有卡恢复到操作前状态。"
                } else if outcome.results.contains(where: { $0.ok }) {
                    message += "\n注意：部分卡的回滚未成功，可能仍保留新卡面，请到卡片详情手动还原。"
                }
                if let first = failures.first {
                    message += "\n\n\(first.name)：\(first.message)"
                }
                alert = AlertItem(title: outcome.rolledBack ? "已回滚" : "批量应用失败",
                                  message: message)
            }
        }
    }
}
