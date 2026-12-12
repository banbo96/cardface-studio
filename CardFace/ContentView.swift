import SwiftUI
import PhotosUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var service = WalletService()
    @AppStorage("cardface.acceptedRisk") private var acceptedRisk = false
    @State private var showDisclaimer = false
    @State private var showSignatureAlert = false
    @State private var signatureAlertShown = false
    @State private var searchText = ""
    @State private var cardFilter: CardFilter = .all

    private var bankCards: [WalletCard] { service.cards.filter { $0.isModifiable && !$0.isTransit } }
    private var transitCards: [WalletCard] { service.cards.filter { $0.isModifiable && $0.isTransit } }
    private var modifiableCards: [WalletCard] { service.cards.filter(\.isModifiable) }

    private var filteredBankCards: [WalletCard] {
        guard cardFilter != .transit else { return [] }
        return bankCards.filter { matchesSearch($0) }
    }

    private var filteredTransitCards: [WalletCard] {
        guard cardFilter != .bank else { return [] }
        return transitCards.filter { matchesSearch($0) }
    }

    private func matchesSearch(_ card: WalletCard) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return card.name.localizedCaseInsensitiveContains(query)
            || card.organization.localizedCaseInsensitiveContains(query)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    statusHeader
                }

                if SignatureIdentity.statusLevel != .ok {
                    Section {
                        NavigationLink {
                            AboutView(service: service)
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: SignatureIdentity.canScan
                                      ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                                    .foregroundStyle(SignatureIdentity.canScan ? Color.orange : Color.red)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(SignatureIdentity.canScan
                                         ? "Ad Hoc / 非开发签名（可尝试扫描）"
                                         : "签名身份不匹配，扫描会失败")
                                        .font(.subheadline.weight(.semibold))
                                    Text(SignatureIdentity.statusText)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if !modifiableCards.isEmpty {
                    Section {
                        Picker("显示", selection: $cardFilter) {
                            ForEach(CardFilter.allCases) { filter in
                                Text(filter.title).tag(filter)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                if !filteredBankCards.isEmpty {
                    Section("银行卡") {
                        ForEach(filteredBankCards) { card in
                            NavigationLink {
                                CardDetailView(card: card, service: service)
                            } label: {
                                CardRow(card: card, service: service)
                            }
                        }
                    }
                }

                if !filteredTransitCards.isEmpty {
                    Section("交通卡") {
                        ForEach(filteredTransitCards) { card in
                            NavigationLink {
                                CardDetailView(card: card, service: service)
                            } label: {
                                CardRow(card: card, service: service)
                            }
                        }
                    }
                }

                if modifiableCards.isEmpty && !service.isScanning {
                    Section {
                        ContentUnavailableView(
                            "还没有可更换的卡片",
                            systemImage: "creditcard",
                            description: Text("确认钱包里已有银行卡或交通卡，然后点右上角刷新。")
                        )
                    }
                } else if filteredBankCards.isEmpty && filteredTransitCards.isEmpty
                            && !service.isScanning {
                    Section {
                        ContentUnavailableView(
                            "没有匹配的卡片",
                            systemImage: "magnifyingglass",
                            description: Text("换个搜索词，或切换筛选条件。")
                        )
                    }
                }

                if let error = service.errorMessage {
                    Section("错误") {
                        Text(error).font(.footnote).foregroundStyle(.red)
                        Text("扫描失败时请到“关于”页检查签名身份：应用标识必须与签名 App ID 匹配；匹配的 Ad Hoc 可先尝试，若失败请改用 Apple Development。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if !service.log.isEmpty {
                            DisclosureGroup("最近日志") {
                                Text(service.recentLog(12))
                                    .font(.caption2.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                        Button("重试扫描") { service.scan() }
                            .disabled(service.isScanning)
                    }
                }

                Section {
                    NavigationLink {
                        BatchApplyView(service: service)
                    } label: {
                        Label("批量应用", systemImage: "square.stack.3d.up")
                    }
                    NavigationLink {
                        BackupManagerView(service: service)
                    } label: {
                        Label("备份管理", systemImage: "externaldrive")
                    }
                    NavigationLink {
                        HistoryView(service: service)
                    } label: {
                        Label("更换记录", systemImage: "clock.arrow.circlepath")
                    }
                    NavigationLink {
                        RepairGuideView(service: service)
                    } label: {
                        Label("错误修复向导", systemImage: "wrench.and.screwdriver")
                    }
                }

                Section {
                    Text("卡面文件只影响钱包的本地显示缓存，不涉及 Secure Element 里的余额或支付凭证。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } footer: {
                    Text(AppVersion.authorLine)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .multilineTextAlignment(.center)
                }
            }
            .refreshable { await service.scanAsync() }
            .searchable(text: $searchText,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "搜索卡名或机构")
            .navigationTitle("卡面工坊")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if !acceptedRisk {
                            showDisclaimer = true
                        } else if !SignatureIdentity.canScan {
                            showSignatureAlert = true
                        } else {
                            service.scan()
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(service.isScanning)
                }
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { AboutView(service: service) } label: { Image(systemName: "info.circle") }
                }
            }
            .onAppear {
                if ProcessInfo.processInfo.environment["CARDFACE_DEBUG_AUTOSCAN"] == "1" {
                    if service.cards.isEmpty && !service.isScanning { service.scan() }
                } else if acceptedRisk {
                    if service.cards.isEmpty && !service.isScanning {
                        if SignatureIdentity.canScan {
                            service.scan()
                        } else if !signatureAlertShown {
                            signatureAlertShown = true
                            showSignatureAlert = true
                        }
                    }
                } else {
                    showDisclaimer = true
                }
            }
            .sheet(isPresented: $showDisclaimer) {
                DisclaimerView(accepted: $acceptedRisk) {
                    showDisclaimer = false
                    if service.cards.isEmpty {
                        if SignatureIdentity.canScan {
                            service.scan()
                        } else {
                            showSignatureAlert = true
                        }
                    }
                }
                .interactiveDismissDisabled()
            }
            .alert("签名身份不匹配", isPresented: $showSignatureAlert) {
                Button("仍要扫描") { service.scan() }
                Button("取消", role: .cancel) {}
            } message: {
                Text(SignatureIdentity.statusText +
                     "\n\nIPA 的应用标识（Bundle ID）必须与签名描述文件（profile）的 App ID 一致（或使用通配符）。请先用 scripts/set-bundle-id.sh 改 IPA，再重新签名。\n\n匹配的 Ad Hoc 签名也可尝试；Apple Development 更稳。不要用 LiveContainer。")
            }
        }
    }

    @ViewBuilder
    private var statusHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: service.isScanning
                  ? "hourglass"
                  : (service.errorMessage == nil ? "checkmark.shield" : "exclamationmark.triangle"))
                .font(.title2)
                .foregroundStyle(service.errorMessage == nil ? Color.accentColor : Color.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(service.status).font(.subheadline.weight(.medium))
                Text("仅限本人设备与本人卡片 · 修改前自动备份")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if service.isScanning {
                Spacer()
                ProgressView()
            }
        }
        .padding(.vertical, 4)
    }
}

struct CardRow: View {
    let card: WalletCard
    @ObservedObject var service: WalletService
    @State private var image: UIImage?
    @State private var alert: AlertItem?
    @State private var isRestoring = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.12))
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().accessibilityHidden(true)
                } else {
                    Image(systemName: card.isTransit ? "tram.fill" : "creditcard.fill")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 86, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 4) {
                Text(card.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(card.organization).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    Badge(text: card.isTransit ? "交通卡" : "银行卡",
                          color: card.isTransit ? .green : .blue)
                    if card.isDynamicCard { Badge(text: "动态卡面", color: .orange) }
                    if card.hasBackup {
                        Badge(text: "有备份", color: .orange)
                    } else {
                        Badge(text: "无备份", color: .gray)
                    }
                    if card.has3x { Badge(text: "3x", color: .gray) }
                    if card.hasPDF { Badge(text: "PDF", color: .gray) }
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(card.name)，\(card.organization)，\(card.hasBackup ? "有备份" : "无备份")")
        .task(id: service.thumbnailRevision) {
            image = await service.thumbnail(cardID: card.id)
        }
        .contextMenu {
            Button {
                confirmRestore()
            } label: {
                Label("还原原卡面", systemImage: "arrow.uturn.backward")
            }
            .disabled(!card.hasBackup || isRestoring)
        }
        .alert(item: $alert) { item in
            if let action = item.action, let actionTitle = item.actionTitle {
                return Alert(
                    title: Text(item.title),
                    message: Text(item.message),
                    primaryButton: item.destructive
                        ? .destructive(Text(actionTitle), action: action)
                        : .default(Text(actionTitle), action: action),
                    secondaryButton: .cancel(Text("取消"))
                )
            }
            return Alert(title: Text(item.title), message: Text(item.message),
                         dismissButton: .default(Text("好")))
        }
    }

    private func confirmRestore() {
        guard card.hasBackup else {
            alert = AlertItem(title: "没有备份", message: "这张卡还没有原始备份，先在详情页应用一次卡面。")
            return
        }
        alert = AlertItem(
            title: "还原原卡面？",
            message: "将把「\(card.name)」的原始备份写入当前卡面，覆盖当前显示。还原前会自动保存当前卡面。",
            actionTitle: "确认还原",
            destructive: true,
            action: { restore() }
        )
    }

    private func restore() {
        isRestoring = true
        Task {
            let outcome = await service.restore(cardID: card.id)
            isRestoring = false
            alert = AlertItem(
                title: outcome.ok ? "已还原" : "还原失败",
                message: outcome.ok
                    ? outcome.message + "。请强制退出钱包后重新打开。"
                    : outcome.message
            )
        }
    }
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

struct PreviewImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

enum CardFilter: String, CaseIterable, Identifiable {
    case all
    case bank
    case transit

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部"
        case .bank: return "银行卡"
        case .transit: return "交通卡"
        }
    }
}

struct CardDetailView: View {
    let card: WalletCard
    @ObservedObject var service: WalletService
    @Environment(\.openURL) private var openURL

    @State private var currentImage: UIImage?
    @State private var currentImageLoaded = false
    @State private var selectedImage: UIImage?
    @State private var photoItem: PhotosPickerItem?
    @State private var cropSource: UIImage?
    @State private var showCrop = false
    @State private var isBusy = false
    @State private var alert: AlertItem?
    @State private var backupKnown: Bool?
    @State private var cropAspect: CGFloat = 1536.0 / 969.0
    @State private var artSizeText = "读取中…"
    @State private var showFileImporter = false
    @State private var targetSize = CGSize(width: 1536, height: 969)
    @State private var previewItem: PreviewImage?

    private var hasBackup: Bool { backupKnown ?? card.hasBackup }

    private var variantText: String {
        var parts: [String] = []
        if card.has2x { parts.append("@2x") }
        if card.has3x { parts.append("@3x") }
        if card.hasPDF { parts.append("PDF") }
        return parts.isEmpty ? "无" : parts.joined(separator: " / ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                artSection(title: "当前卡面", image: currentImage,
                           placeholder: currentImageLoaded ? "无法读取当前卡面" : "正在读取当前卡面…",
                           loaded: currentImageLoaded)
                if let selectedImage {
                    artSection(title: "新卡面预览", image: selectedImage, placeholder: "")
                }
                picker
                applyButtons
                if isBusy {
                    ProgressView(service.applyStage ?? "正在处理…")
                        .frame(maxWidth: .infinity)
                }
                hints
            }
            .padding()
        }
        .navigationTitle(card.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if currentImage == nil {
                currentImage = await service.preview(cardID: card.id, highQuality: true)
                currentImageLoaded = true
            }
            let sizes = await service.artSizes(cardID: card.id)
            targetSize = sizes.threeX
            cropAspect = sizes.threeX.width / max(sizes.threeX.height, 1)
            artSizeText = "\(Int(sizes.threeX.width))×\(Int(sizes.threeX.height))"
        }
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
        .sheet(item: $previewItem) { item in
            NavigationStack {
                VStack(spacing: 12) {
                    Image(uiImage: item.image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .padding()
                    Text("这是按 \(artSizeText) 渲染的最终效果。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .navigationTitle("最终效果")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { previewItem = nil }
                    }
                }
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
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(card.organization).font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Badge(text: card.isTransit ? "交通卡" : "银行卡",
                      color: card.isTransit ? .green : .blue)
                if hasBackup {
                    Badge(text: "有备份", color: .orange)
                } else {
                    Badge(text: "无备份", color: .gray)
                }
                if card.isDynamicCard { Badge(text: "动态卡面", color: .orange) }
                if card.has2x { Badge(text: "2x", color: .gray) }
                if card.has3x { Badge(text: "3x", color: .gray) }
                if card.hasPDF { Badge(text: "PDF", color: .gray) }
            }
            if card.isDynamicCard {
                Text("Apple Card 使用动态 Metal 渲染，无法用静态图替换卡面。")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func artSection(title: String, image: UIImage?, placeholder: String,
                            loaded: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Color.clear
                .aspectRatio(1536.0 / 969.0, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill().accessibilityLabel(title)
                    } else if !loaded {
                        VStack(spacing: 8) {
                            ProgressView()
                            Text(placeholder).font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "photo.badge.exclamationmark")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text(placeholder).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(.secondary.opacity(0.25))
                )
        }
    }

    private var picker: some View {
        VStack(spacing: 10) {
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label("从相册选择图片", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.accentColor.opacity(0.12))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .disabled(isBusy || card.isDynamicCard)

            Button {
                showFileImporter = true
            } label: {
                Label("从“文件”选择", systemImage: "folder")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.secondary.opacity(0.10))
                    .foregroundStyle(.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .disabled(isBusy || card.isDynamicCard)
        }
    }

    private var applyButtons: some View {
        VStack(spacing: 10) {
            if selectedImage != nil {
                Button {
                    previewFinal()
                } label: {
                    Label("查看最终效果", systemImage: "eye")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy || card.isDynamicCard)
            }

            Button {
                alert = AlertItem(
                    title: "应用新卡面？",
                    message: "目标尺寸：\(artSizeText)（@3x）\n写入变体：\(variantText)\n原始备份：\(hasBackup ? "已有" : "首次应用时创建")\n\n首次应用会把原卡面备份到应用沙盒；重复应用不会覆盖原始备份。应用后需要强制退出钱包再打开。",
                    actionTitle: "备份原图并应用",
                    action: { apply() }
                )
            } label: {
                Label("应用卡面", systemImage: "checkmark.seal.fill")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedImage == nil || isBusy || card.isDynamicCard)

            Button {
                alert = AlertItem(
                    title: "还原原卡面？",
                    message: "将从应用沙盒的原始备份恢复这张卡的卡面。",
                    actionTitle: "还原",
                    destructive: true,
                    action: { restore() }
                )
            } label: {
                Label("还原原卡面", systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
            }
            .buttonStyle(.bordered)
            .disabled(!hasBackup || isBusy)

            if service.lastRestoreUndo?.cardID == card.id {
                Button {
                    undoRestore()
                } label: {
                    Label("撤销还原", systemImage: "arrow.uturn.forward")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)
            }
        }
    }

    private var hints: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("应用后从多任务强制退出钱包，再重新打开即可看到新卡面。", systemImage: "info.circle")
            Label("卡面修改只影响本地显示，不改变余额或支付凭证。", systemImage: "lock.shield")
            Button {
                openWallet()
            } label: {
                Label("打开钱包", systemImage: "wallet.pass")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.bordered)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private func openWallet() {
        if let url = URL(string: "wallet://") {
            openURL(url)
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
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
            isBusy = true
            Task {
                defer { isBusy = false }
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
        let sizes = await service.artSizes(cardID: card.id)
        targetSize = sizes.threeX
        cropAspect = sizes.threeX.width / max(sizes.threeX.height, 1)
        cropSource = image
        showCrop = true
    }

    private func previewFinal() {
        guard let selectedImage else { return }
        previewItem = PreviewImage(image: ImageEngine.resizedImage(selectedImage, size: targetSize))
    }

    private func apply() {
        guard !card.isDynamicCard else {
            alert = AlertItem(title: "不支持", message: "Apple Card 使用动态渲染，无法用静态图替换卡面。")
            return
        }
        guard let selectedImage else { return }
        isBusy = true
        Task {
            let outcome = await service.apply(cardID: card.id, image: selectedImage)
            isBusy = false
            if outcome.ok {
                backupKnown = true
                currentImage = await service.preview(cardID: card.id, highQuality: true)
                alert = AlertItem(title: "已应用", message: outcome.message + "。\n\n请从多任务强制退出钱包再重新打开。")
            } else {
                alert = AlertItem(title: "应用失败", message: outcome.message)
            }
        }
    }

    private func restore() {
        isBusy = true
        Task {
            let outcome = await service.restore(cardID: card.id)
            isBusy = false
            if outcome.ok {
                currentImage = await service.preview(cardID: card.id, highQuality: true)
                alert = AlertItem(title: "已还原", message: outcome.message + "。\n\n请从多任务强制退出钱包再重新打开。")
            } else {
                alert = AlertItem(title: "还原失败", message: outcome.message)
            }
        }
    }

    private func undoRestore() {
        isBusy = true
        Task {
            let outcome = await service.undoLastRestore()
            isBusy = false
            if outcome.ok {
                currentImage = await service.preview(cardID: card.id, highQuality: true)
                alert = AlertItem(title: "已撤销还原", message: outcome.message + "。\n\n请从多任务强制退出钱包再重新打开。")
            } else {
                alert = AlertItem(title: "撤销失败", message: outcome.message)
            }
        }
    }
}

struct DisclaimerView: View {
    @Binding var accepted: Bool
    var onStart: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false
    @State private var remaining = 5

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("使用前请阅读").font(.title2.bold())
                    Text("卡面工坊使用未修补的 iOS 漏洞（hotd0g 沙盒逃逸）修改 Apple 钱包的本地卡面缓存。它只适用于你自己的设备和你自己的卡片。")

                    VStack(alignment: .leading, spacing: 8) {
                        bullet("需要侧载；免费开发者签名 7 天后失效。")
                        bullet("这不是 Apple 官方功能，可能违反 Apple/银行/交通卡服务条款。")
                        bullet("修改失败可能导致该卡需要重新添加到钱包；应用前会自动备份原卡面。")
                        bullet("卸载 App 不会自动还原已修改卡面；卸载前请先还原原卡面，或在备份管理导出备份。")
                        bullet("卡面文件不影响 Secure Element 中的余额和支付凭证。")
                        bullet("本应用不联网、不上传数据。")
                    }

                    Toggle("我已了解风险，且仅用于本人设备/本人卡片", isOn: $confirm)
                        .disabled(remaining > 0)

                    if remaining > 0 {
                        Text("请完整阅读风险提示，\(remaining) 秒后可继续")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }

                    Button(remaining > 0 ? "请阅读（\(remaining)s）" : "开始使用") {
                        accepted = true
                        onStart()
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!confirm || remaining > 0)
                    .frame(maxWidth: .infinity)

                    Spacer(minLength: 20)
                }
                .padding()
            }
            .navigationTitle("卡面工坊")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(remaining > 0 ? "退出（\(remaining)s）" : "退出") {
                        exit(0)
                    }
                    .disabled(remaining > 0)
                }
            }
        }
        .task {
            while remaining > 0 && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                remaining -= 1
            }
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "circle.fill")
                .font(.system(size: 5))
                .padding(.top, 6)
            Text(text).font(.subheadline)
        }
    }
}

struct AboutView: View {
    @ObservedObject var service: WalletService
    @State private var health: [HealthCheckItem] = []
    @State private var isChecking = false

    private func healthColor(_ status: HealthStatus) -> Color {
        switch status {
        case .ok: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    private func healthIcon(_ status: HealthStatus) -> String {
        switch status {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private func healthText(_ status: HealthStatus) -> String {
        switch status {
        case .ok: return "正常"
        case .warning: return "注意"
        case .error: return "异常"
        }
    }

    private var healthReport: String {
        health.map { "\($0.title)：\(healthText($0.status)) — \($0.detail)" }
            .joined(separator: "\n")
    }

    private func runHealth() {
        isChecking = true
        Task {
            health = await service.runHealthCheck()
            isChecking = false
        }
    }
    private var signatureIcon: String {
        switch SignatureIdentity.statusLevel {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    private var signatureColor: Color {
        switch SignatureIdentity.statusLevel {
        case .ok: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }

    private var signatureDetail: String {
        switch SignatureIdentity.statusLevel {
        case .ok:
            return "应用标识与签名 App ID 匹配，且是开发签名。"
        case .warning:
            return "应用标识与签名 App ID 已匹配；Ad Hoc 签名可先尝试扫描。若扫描失败，请改用 Apple Development。"
        case .error:
            return "应用标识与签名 App ID 不匹配，扫描会失败。请改 IPA 的应用标识（Bundle ID）或使用通配符后重新签名。"
        }
    }

    var body: some View {
        List {
            Section("签名身份（排查用）") {
                LabeledContent("应用标识（Bundle ID）", value: SignatureIdentity.bundleID)
                LabeledContent("签名 App ID", value: SignatureIdentity.appID)
                LabeledContent("团队 ID", value: SignatureIdentity.teamID)
                LabeledContent("调试权限", value: SignatureIdentity.getTaskAllow ? "是" : "否")

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: signatureIcon)
                        .foregroundStyle(signatureColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(SignatureIdentity.statusText)
                            .font(.subheadline.weight(.semibold))
                        Text(signatureDetail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Button("复制签名信息") {
                    UIPasteboard.general.string = SignatureIdentity.diagnosticText
                }
            }

            Section("一键体检") {
                Button {
                    runHealth()
                } label: {
                    Label(isChecking ? "正在检查…" : "运行体检", systemImage: "stethoscope")
                }
                .disabled(isChecking)

                if isChecking {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }

                ForEach(health) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: healthIcon(item.status))
                            .foregroundStyle(healthColor(item.status))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.subheadline.weight(.semibold))
                            Text(item.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }

                if !health.isEmpty {
                    Button("复制体检报告") {
                        UIPasteboard.general.string = healthReport
                    }
                }
            }

            Section("卡面工坊 \(AppVersion.short)") {
                Text("自动发现钱包中的银行卡/交通卡，从相册选择图片，裁剪为 1536×969，备份原卡面后写入本地缓存。")
            }
            Section("卸载与卡面保留") {
                Text("卡面写在 Wallet 的本地缓存中，卸载 App 不会立即还原。")
                Text("重新添加卡片、Wallet 重新下载资料、iOS 更新或恢复、换机、退出 iCloud、缓存重建等，都可能恢复官方卡面。")
                Text("卸载 App 会删除 App 内的原始备份和历史快照；卸载前请先还原原卡面，或在“备份管理”导出 .cardfacebackup 到“文件”。")
            }
            Section("风险") {
                Text("底层使用 hotd0g 沙盒逃逸（未修补 0-day）。仅限本人设备、本人卡片、个性化用途；不要用于欺诈或未经授权的访问。")
                Text("卡面文件不在 pass 签名清单中，因此替换不会触发 SHA1/签名校验；但钱包应用可能在后续更新时重新下载官方卡面。")
            }
            Section("官方替代") {
                Text("北京、上海、广州、西安、苏州、长沙等城市的交通卡可通过当地交通卡应用免费更换卡面；银行卡目前没有官方自定义入口。")
            }
            Section("开源与许可") {
                Text("hotd0g：Simon Münch（lostfnm），GPL-3.0。")
                Text("裁剪组件参考 AirCard-iOS（Mak5er），MIT。")
                Text("本应用仅本地运行，不联网。")
            }
            Section {
                Text(AppVersion.authorLine)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}
