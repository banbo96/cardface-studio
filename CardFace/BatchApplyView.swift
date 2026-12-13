import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct BatchApplyView: View {
    @ObservedObject var service: WalletService

    @State private var selected: Set<String> = []
    @State private var images: [String: UIImage] = [:]
    @State private var photoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var pickingCardID: String?
    @State private var cropCardID: String?
    @State private var cropSource: UIImage?
    @State private var cropAspect: CGFloat = 1536.0 / 969.0
    @State private var cropTargetSize = CGSize(width: 1536, height: 969)
    @State private var showCrop = false
    @State private var isWorking = false
    @State private var alert: AlertItem?
    @State private var progressDone = 0
    @State private var progressTotal = 0
    @State private var batchTask: Task<Void, Never>?
    @State private var results: [BatchApplyResult] = []

    private var selectableCards: [WalletCard] {
        service.cards.filter { $0.isModifiable && !$0.isDynamicCard }
    }
    private var bankCards: [WalletCard] { selectableCards.filter { !$0.isTransit } }
    private var transitCards: [WalletCard] { selectableCards.filter { $0.isTransit } }
    private var selectedCards: [WalletCard] {
        service.cards.filter { selected.contains($0.id) }
    }
    private var missingImageCount: Int {
        selected.filter { images[$0] == nil }.count
    }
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
                            images.removeAll()
                        } else {
                            selected = Set(selectableCards.map { $0.id })
                        }
                    }
                    .disabled(isWorking)
                }
                Text("为每张已选卡单独选择一张图片；未选图片的卡不会写入。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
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
                        description: Text("先回主列表扫描 钱包卡片。")
                    )
                }
            }

            Section {
                Button {
                    alert = AlertItem(
                        title: "应用到 \(selected.count) 张卡？",
                        message: "每张卡会使用各自选择的图片，并先备份当前卡面；任一张失败会自动回滚本次已成功的卡。",
                        actionTitle: "备份并应用",
                        action: { runBatch() }
                    )
                } label: {
                    Label("应用到 \(selected.count) 张卡", systemImage: "square.stack.3d.up.fill")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty || missingImageCount > 0 || isWorking)

                if !selected.isEmpty && missingImageCount > 0 {
                    Text("还需为 \(missingImageCount) 张卡选择图片")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if isWorking {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(
                            value: progressTotal == 0 ? 0 : Double(progressDone),
                            total: Double(max(progressTotal, 1))
                        )
                        Text("正在处理 \(progressDone) / \(progressTotal)…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let stage = service.applyStage {
                            Text(stage)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("当前阶段：\(stage)")
                        }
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

                Text("每张卡使用各自选择的图片；每张卡会先备份当前卡面，任一张失败会自动回滚本次已成功的卡。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("批量应用")
        .navigationBarTitleDisplayMode(.inline)
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in loadPhoto(item) }
        .sheet(isPresented: $showCrop) {
            if let cropSource {
                CardPhotoCropView(image: cropSource, aspect: cropAspect) { cropped in
                    if let cropCardID {
                        images[cropCardID] = ImageEngine.resizedImage(cropped,
                                                                      size: cropTargetSize)
                    }
                    cropCardID = nil
                    photoItem = nil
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
        .onDisappear { batchTask?.cancel() }
    }

    @ViewBuilder
    private func selectionRow(_ card: WalletCard) -> some View {
        HStack(spacing: 10) {
            Button {
                toggle(card.id)
            } label: {
                Image(systemName: selected.contains(card.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected.contains(card.id) ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(isWorking)

            VStack(alignment: .leading, spacing: 3) {
                Text(card.name).font(.subheadline.weight(.semibold))
                Text(card.organization)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Badge(text: card.isTransit ? "交通卡" : "银行卡",
                              color: card.isTransit ? .green : .blue)
                        if card.hasBackup { Badge(text: "有备份", color: .orange) }
                    }
            }

            Spacer(minLength: 4)

            if selected.contains(card.id) {
                if let image = images[card.id] {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 66, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    Menu {
                        imageMenu(card)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                    }
                    .disabled(isWorking)
                } else {
                    Menu {
                        imageMenu(card)
                    } label: {
                        Label("选择图片", systemImage: "photo.badge.plus")
                            .font(.caption)
                    }
                    .disabled(isWorking)
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func imageMenu(_ card: WalletCard) -> some View {
        Button("从相册选择") { beginPicking(card.id, photos: true) }
        Button("从“文件”选择") { beginPicking(card.id, photos: false) }
        if images[card.id] != nil {
            Button("移除图片", role: .destructive) {
                images.removeValue(forKey: card.id)
            }
        }
    }

    private func toggle(_ cardID: String) {
        if selected.contains(cardID) {
            selected.remove(cardID)
            images.removeValue(forKey: cardID)
        } else {
            selected.insert(cardID)
        }
    }

    private func beginPicking(_ cardID: String, photos: Bool) {
        pickingCardID = cardID
        if photos {
            showPhotoPicker = true
        } else {
            showFileImporter = true
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem?) {
        guard let item, let cardID = pickingCardID else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = await decodeImage(data) else {
                alert = AlertItem(title: "无法读取图片", message: "请换一张图片，或先把图片下载到相册。")
                return
            }
            photoItem = nil
            await presentCrop(with: image, cardID: cardID)
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first, let cardID = pickingCardID else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                alert = AlertItem(title: "无法读取文件", message: "请确认文件是图片，并重新选择。")
                return
            }
            isWorking = true
            Task {
                defer { isWorking = false }
                guard let image = await decodeImage(data) else {
                    alert = AlertItem(title: "无法读取图片", message: "请换一张图片，或先把图片下载到相册。")
                    return
                }
                await presentCrop(with: image, cardID: cardID)
            }
        case .failure(let error):
            alert = AlertItem(title: "无法读取文件", message: error.localizedDescription)
        }
    }

    private func decodeImage(_ data: Data) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            ImageEngine.safeImageFromData(data, maxDimension: 2560)
        }.value
    }

    private func presentCrop(with image: UIImage, cardID: String) async {
        let sizes = await service.artSizes(cardID: cardID)
        cropTargetSize = sizes.threeX
        cropAspect = sizes.threeX.width / max(sizes.threeX.height, 1)
        cropCardID = cardID
        cropSource = image
        showCrop = true
    }

    private func runBatch() {
        let items: [(card: WalletCard, image: UIImage)] = selectedCards.compactMap { card in
            guard let image = images[card.id] else { return nil }
            return (card: card, image: image)
        }
        guard !items.isEmpty, items.count == selectedCards.count else {
            alert = AlertItem(title: "还缺少图片", message: "请先为每张已选卡选择图片。")
            return
        }
        progressDone = 0
        progressTotal = items.count
        results = []
        isWorking = true
        batchTask = Task {
            let outcome = await service.applyBatch(items: items) { done, total in
                progressDone = done
                progressTotal = total
            }
            results = outcome.results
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
                    message: "\(outcome.results.count) 张卡已写入各自选择的卡面。请强制退出钱包 后重新打开。"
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
