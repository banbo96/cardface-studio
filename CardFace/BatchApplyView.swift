import SwiftUI
import PhotosUI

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
                    Label("选择一张图片", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.accentColor.opacity(0.12))
                        .foregroundStyle(Color.accentColor)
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
                        Text("正在处理 \(min(progressDone + 1, progressTotal)) / \(progressTotal)…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("每张卡会先备份当前卡面；完成后需要强制退出 Wallet 再重新打开。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("批量应用")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: photoItem) { _, item in loadPhoto(item) }
        .sheet(isPresented: $showCrop) {
            if let cropSource {
                CardPhotoCropView(image: cropSource) { cropped in
                    selectedImage = cropped
                }
            }
        }
        .confirmationDialog(
            "应用到 \(selected.count) 张卡？",
            isPresented: $confirmApply
        ) {
            Button("备份并应用") { runBatch() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将向选中的每张卡写入同一张卡面图。每张卡会先备份当前卡面；批量写入失败的单卡会自动回滚。")
        }
        .alert(item: $alert) { item in
            Alert(title: Text(item.title), message: Text(item.message), dismissButton: .default(Text("好")))
        }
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
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = ImageEngine.safeImageFromData(data, maxDimension: 2560) else {
                alert = AlertItem(title: "无法读取图片", message: "请换一张图片，或先把图片下载到相册。")
                return
            }
            cropSource = image
            showCrop = true
        }
    }

    private func runBatch() {
        guard !selected.isEmpty, let image = selectedImage else { return }
        let ids = service.cards.filter { selected.contains($0.id) }.map { $0.id }
        guard !ids.isEmpty else { return }
        progressDone = 0
        progressTotal = ids.count
        isWorking = true
        Task {
            let (success, failures) = await service.applyBatch(cardIDs: ids, image: image) { done, total in
                progressDone = done
                progressTotal = total
            }
            isWorking = false
            if failures.isEmpty {
                alert = AlertItem(
                    title: "已应用",
                    message: "\(success) 张卡已写入新卡面。请强制退出 Wallet 后重新打开。"
                )
            } else {
                alert = AlertItem(
                    title: "部分完成",
                    message: "成功 \(success) 张，失败 \(failures.count) 张：\n" + failures.prefix(6).joined(separator: "\n")
                )
            }
        }
    }
}
