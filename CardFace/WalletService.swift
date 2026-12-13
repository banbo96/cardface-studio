import Foundation
import UIKit

@MainActor
final class WalletService: ObservableObject {
    @Published var cards: [WalletCard] = []
    @Published var isScanning = false
    @Published var status = "尚未扫描"
    @Published var errorMessage: String?
    @Published var log: [String] = []
    @Published private(set) var thumbnailRevisions: [String: Int] = [:]
    @Published var lastRestoreUndo: RestoreUndo?
    @Published var lastScanAt: Date?
    @Published var applyStage: String?
    @Published var history: [ChangeRecord] = []

    private let queue = DispatchQueue(label: "cardface.wallet.bridge")
    private let thumbnailCache = NSCache<NSString, UIImage>()
    private let backupThumbnailCache = NSCache<NSString, UIImage>()
    private let thumbnailDirectory: URL
    private var scanContinuation: CheckedContinuation<Void, Never>?
    private var cleanedTempCount = 0
    private static var loggerInstalled = false

    init() {
        thumbnailCache.countLimit = 64
        backupThumbnailCache.countLimit = 64
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        thumbnailDirectory = caches.appendingPathComponent("CardFaceThumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: thumbnailDirectory,
                                                 withIntermediateDirectories: true)

        if !Self.loggerInstalled {
            Self.loggerInstalled = true
            hd_set_logger { [weak self] line in
                let text = line ?? ""
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.log.append(text)
                    if self.log.count > 300 { self.log.removeFirst(100) }
                }
            }
        }
        loadHistory()
        cleanedTempCount = cleanupTemporaryFiles()
        if cleanedTempCount > 0 {
            log.append("启动清理：移除 \(cleanedTempCount) 个残留临时项。")
        }
    }

    func recentLog(_ count: Int = 8) -> String {
        log.suffix(count).joined(separator: "\n")
    }

    func scanAsync() async {
        guard !isScanning else { return }
        await withCheckedContinuation { continuation in
            scanContinuation = continuation
            scan()
        }
    }

    /// Free space available for important writes, in bytes. 0 means unknown.
    func availableBytes() -> Int64 {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey]
        if let value = try? walletBackupDirectory.resourceValues(forKeys: keys)
            .volumeAvailableCapacityForImportantUsage {
            return value
        }
        let fallbackKeys: Set<URLResourceKey> = [.volumeAvailableCapacityKey]
        if let value = try? walletBackupDirectory.resourceValues(forKeys: fallbackKeys)
            .volumeAvailableCapacity {
            return Int64(value)
        }
        return 0
    }

    func backupStorageBytes() -> Int64 {
        loadBackups().reduce(0) { $0 + Int64($1.totalSizeWithVersions) }
    }

    private var historyURL: URL {
        walletBackupDirectory.appendingPathComponent("history.json")
    }

    private func cleanupTemporaryFiles() -> Int {
        let fm = FileManager.default
        guard let cards = try? fm.contentsOfDirectory(
            at: walletBackupDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return 0 }

        var removed = 0
        for cardDir in cards {
            guard (try? cardDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                continue
            }
            if cardDir.lastPathComponent.hasPrefix(".import-") {
                try? fm.removeItem(at: cardDir)
                removed += 1
                continue
            }

            let snapshots = cardDir.appendingPathComponent("snapshots", isDirectory: true)
            let snapshotDirs = (try? fm.contentsOfDirectory(
                at: snapshots, includingPropertiesForKeys: [.isDirectoryKey], options: []
            )) ?? []
            for snapshot in snapshotDirs {
                guard (try? snapshot.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    continue
                }
                let files = (try? fm.contentsOfDirectory(
                    at: snapshot, includingPropertiesForKeys: nil, options: []
                )) ?? []
                for file in files where file.lastPathComponent.hasSuffix(".hotd0g.tmp")
                    || file.lastPathComponent.hasSuffix(".hotd0g.rb") {
                    try? fm.removeItem(at: file)
                    removed += 1
                }
                let art = ((try? fm.contentsOfDirectory(
                    at: snapshot, includingPropertiesForKeys: nil, options: []
                )) ?? []).filter { Self.isArtName($0.lastPathComponent) }
                if art.isEmpty {
                    try? fm.removeItem(at: snapshot)
                    removed += 1
                }
            }

            let files = (try? fm.contentsOfDirectory(
                at: cardDir, includingPropertiesForKeys: nil, options: []
            )) ?? []
            for file in files where file.lastPathComponent.hasSuffix(".hotd0g.tmp")
                || file.lastPathComponent.hasSuffix(".hotd0g.rb") {
                try? fm.removeItem(at: file)
                removed += 1
            }
        }
        return removed
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let records = try? JSONDecoder().decode([ChangeRecord].self, from: data) else {
            return
        }
        history = records
    }

    private func saveHistory() {
        try? FileManager.default.createDirectory(at: walletBackupDirectory,
                                                 withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(history) else { return }
        try? data.write(to: historyURL, options: .atomic)
    }

    private func recordHistory(cardID: String, action: String, ok: Bool,
                               snapshot: String?, message: String?) {
        let name = cards.first(where: { $0.id == cardID })?.name ?? cardID
        history.insert(ChangeRecord(date: Date(), cardID: cardID, cardName: name,
                                    action: action, ok: ok, snapshot: snapshot,
                                    message: message), at: 0)
        if history.count > 200 {
            history.removeLast(history.count - 200)
        }
        saveHistory()
    }

    func clearHistory() {
        history = []
        try? FileManager.default.removeItem(at: historyURL)
    }

    func deleteHistory(_ record: ChangeRecord) {
        history.removeAll { $0.id == record.id }
        saveHistory()
    }

    func runHealthCheck() async -> [HealthCheckItem] {
        var items: [HealthCheckItem] = []

        let signatureStatus: HealthStatus
        if SignatureIdentity.statusLevel == .ok {
            signatureStatus = .ok
        } else if SignatureIdentity.canScan {
            signatureStatus = .warning
        } else {
            signatureStatus = .error
        }
        items.append(HealthCheckItem(
            title: "签名身份",
            status: signatureStatus,
            detail: SignatureIdentity.diagnosticText
        ))

        let modifiable = cards.filter(\.isModifiable).count
        items.append(HealthCheckItem(
            title: "卡片扫描",
            status: modifiable > 0 ? .ok : .warning,
            detail: modifiable > 0
                ? "已发现 \(modifiable) 张可更换卡（共 \(cards.count) 张）"
                : "尚未发现可更换卡片，请先回主列表扫描"
        ))

        let fm = FileManager.default
        try? fm.createDirectory(at: walletBackupDirectory, withIntermediateDirectories: true)
        let backupCount = loadBackups().count
        let backupBytes = backupStorageBytes()
        let writable = fm.isWritableFile(atPath: walletBackupDirectory.path)
        items.append(HealthCheckItem(
            title: "备份目录",
            status: writable ? .ok : .error,
            detail: writable
                ? "\(backupCount) 份备份 · \(ByteCountFormatter.string(fromByteCount: backupBytes, countStyle: .file))"
                : "备份目录不可写"
        ))

        let free = availableBytes()
        let freeText = free > 0
            ? ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            : "未知"
        items.append(HealthCheckItem(
            title: "可用空间",
            status: free == 0 || free > 200 * 1024 * 1024 ? .ok : .warning,
            detail: "当前可用 \(freeText)"
        ))

        let probe: [AnyHashable: Any] = await withCheckedContinuation { cont in
            queue.async {
                let result = hd_wallet_write_probe()
                cont.resume(returning: result as? [AnyHashable: Any] ?? [:])
            }
        }
        let probeOK = probe.bool("ok")
        let probeStage = probe.str("stage")
        let probeErrors = probe["errors"] as? [String] ?? []
        items.append(HealthCheckItem(
            title: "钱包写入探针",
            status: probeOK ? .ok : .error,
            detail: probeOK
                ? "写入/读取/删除探针成功"
                : "失败（\(probeStage.isEmpty ? "未知阶段" : probeStage)）"
                    + (probeErrors.isEmpty ? "" : "：\(probeErrors.prefix(2).joined(separator: "；"))")
        ))

        items.append(HealthCheckItem(
            title: "临时文件",
            status: .ok,
            detail: cleanedTempCount == 0
                ? "无残留临时文件"
                : "启动时清理了 \(cleanedTempCount) 个残留项"
        ))

        items.append(HealthCheckItem(
            title: "环境",
            status: .ok,
            detail: "iOS \(UIDevice.current.systemVersion) · \(AppVersion.display)"
        ))

        return items
    }

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        errorMessage = nil
        status = "正在连接钱包 / 扫描卡片…"
        let scanStart = Date()

        queue.async {
            // Always reconnect: a previous siriactionsd interruption can leave a
            // dead NSXPCConnection cached, making every retry fail with 4097.
            DispatchQueue.main.async { self.status = "正在连接钱包…" }
            hd_forget_connection()
            var raw = hd_wallet_list_cards()
            var dict = raw as? [AnyHashable: Any] ?? [:]
            var retried = false

            if !dict.bool("ok"), SignatureIdentity.canScan, Self.isTransient(dict) {
                retried = true
                DispatchQueue.main.async { self.status = "连接中断，正在重试…" }
                hd_forget_connection()
                raw = hd_wallet_list_cards()
                dict = raw as? [AnyHashable: Any] ?? [:]
            }

            DispatchQueue.main.async { self.status = "正在解析卡片…" }
            let ok = dict.bool("ok")
            var parsed: [WalletCard] = []
            if let arr = dict["cards"] as? [[AnyHashable: Any]] {
                parsed = arr.map { WalletCard(dict: $0) }
            }

            var debugPreview: [String: Any] = [:]
            if ProcessInfo.processInfo.environment["CARDFACE_DEBUG_PREVIEW"] == "1",
               let first = parsed.first {
                let r = hd_wallet_preview(first.id, false)
                let pd = r as? [AnyHashable: Any] ?? [:]
                let data = pd["data"] as? Data
                debugPreview = [
                    "ok": pd.bool("ok"),
                    "source": pd.str("source"),
                    "bytes": data?.count ?? 0,
                    "card": first.name
                ]
                if let data,
                   let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                    try? data.write(to: docs.appendingPathComponent("cardface_debug_preview.png"))
                }
            }

            let elapsed = Date().timeIntervalSince(scanStart)
            DispatchQueue.main.async {
                self.isScanning = false
                self.lastScanAt = Date()
                self.scanContinuation?.resume()
                self.scanContinuation = nil
                if retried {
                    self.log.append("扫描连接中断，已自动重连重试一次。")
                }
                if ok {
                    self.cards = parsed
                    let modifiable = parsed.filter(\.isModifiable).count
                    self.status = modifiable == 0
                        ? "未发现可换卡面的银行卡/交通卡"
                        : "已发现 \(modifiable) 张可换卡面的卡 · \(String(format: "%.1f", elapsed))s"
                    if ProcessInfo.processInfo.environment["CARDFACE_DEBUG"] == "1" {
                        let summary: [String: Any] = [
                            "ok": true,
                            "count": modifiable,
                            "allCount": parsed.count,
                            "elapsed": elapsed,
                            "retried": retried,
                            "cards": parsed.map {
                                [
                                    "name": $0.name,
                                    "organization": $0.organization,
                                    "transit": $0.isTransit,
                                    "modifiable": $0.isModifiable,
                                    "hasBackup": $0.hasBackup,
                                    "has3x": $0.has3x,
                                    "hasPDF": $0.hasPDF
                                ]
                            },
                            "debugPreview": debugPreview
                        ]
                        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
                           let data = try? JSONSerialization.data(withJSONObject: summary,
                                                                  options: [.prettyPrinted, .sortedKeys]) {
                            try? data.write(to: docs.appendingPathComponent("cardface_debug_scan.json"))
                        }
                    }
                } else {
                    self.errorMessage = Self.friendlyError(dict)
                    self.status = SignatureIdentity.canScan
                        ? "扫描失败（漏洞可能已被修补，或 VoiceShortcuts 不可用）"
                        : "扫描失败：签名身份不匹配"
                }
            }
        }
    }

    func preview(cardID: String, highQuality: Bool) async -> UIImage? {
        await withCheckedContinuation { cont in
            queue.async {
                let raw = hd_wallet_preview(cardID, highQuality)
                let dict = raw as? [AnyHashable: Any] ?? [:]
                let data = dict["data"] as? Data
                cont.resume(returning: data.flatMap { UIImage(data: $0) })
            }
        }
    }

    /// Cached list thumbnail; reads @2x once, downsamples, stores on disk.
    func thumbnail(cardID: String) async -> UIImage? {
        let key = cardID as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }

        let url = thumbnailURL(cardID)
        if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
            thumbnailCache.setObject(image, forKey: key)
            return image
        }

        guard let full = await preview(cardID: cardID, highQuality: false) else { return nil }
        let image = await Task.detached(priority: .userInitiated) {
            ImageEngine.thumbnail(full, size: CGSize(width: 320, height: 202))
        }.value
        if let data = image.pngData() {
            try? FileManager.default.createDirectory(at: thumbnailDirectory,
                                                     withIntermediateDirectories: true)
            try? data.write(to: url)
        }
        thumbnailCache.setObject(image, forKey: key)
        return image
    }

    func invalidateThumbnail(_ cardID: String) {
        thumbnailCache.removeObject(forKey: cardID as NSString)
        try? FileManager.default.removeItem(at: thumbnailURL(cardID))
        thumbnailRevisions[cardID, default: 0] += 1
    }

    func thumbnailRevision(for cardID: String) -> Int {
        thumbnailRevisions[cardID] ?? 0
    }

    func backupThumbnail(for entry: BackupEntry) async -> UIImage? {
        let key = "\(entry.id)-\(entry.modified?.timeIntervalSince1970 ?? 0)" as NSString
        if let cached = backupThumbnailCache.object(forKey: key) { return cached }
        let dir = walletBackupDirectory.appendingPathComponent(entry.id, isDirectory: true)
        let thumb = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            let files = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )) ?? []
            let preferred = [
                "cardBackgroundCombined@2x.png",
                "background@2x.png",
                "cardBackgroundCombined@3x.png",
                "background@3x.png"
            ]
            var source: URL?
            for name in preferred {
                if let match = files.first(where: { $0.lastPathComponent == name }) {
                    source = match
                    break
                }
            }
            if source == nil {
                source = files.first {
                    let name = $0.lastPathComponent
                    return name.hasSuffix(".png") && (name.hasPrefix("background") || name.hasPrefix("strip"))
                }
            }
            guard let source, let data = try? Data(contentsOf: source),
                  let image = UIImage(data: data) else { return nil }
            return ImageEngine.thumbnail(image, size: CGSize(width: 172, height: 108))
        }.value
        guard let thumb else { return nil }
        backupThumbnailCache.setObject(thumb, forKey: key)
        return thumb
    }

    func artSizes(cardID: String) async -> (twoX: CGSize, threeX: CGSize) {
        let raw: [AnyHashable: Any] = await withCheckedContinuation { cont in
            queue.async {
                let r = hd_wallet_art_info(cardID)
                cont.resume(returning: r as? [AnyHashable: Any] ?? [:])
            }
        }

        func clamped(_ size: CGSize) -> CGSize {
            CGSize(width: min(max(size.width, 256), 4096),
                   height: min(max(size.height, 256), 4096))
        }
        func size(_ key: String) -> CGSize? {
            guard let d = raw[key] as? [AnyHashable: Any],
                  let w = (d["width"] as? NSNumber)?.doubleValue,
                  let h = (d["height"] as? NSNumber)?.doubleValue,
                  w >= 64, h >= 64 else { return nil }
            return clamped(CGSize(width: w, height: h))
        }

        let two = size("twoX")
        let three = size("threeX")
        if let two, let three { return (two, three) }
        if let two {
            return (two, clamped(CGSize(width: two.width * 1.5, height: two.height * 1.5)))
        }
        if let three {
            return (clamped(CGSize(width: three.width / 1.5, height: three.height / 1.5)), three)
        }
        return (CGSize(width: 1024, height: 646), CGSize(width: 1536, height: 969))
    }

    nonisolated private static func encodePNG(_ image: UIImage, size: CGSize) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            ImageEngine.resizedPNG(image, size: size)
        }.value
    }

    nonisolated private static func encodePDF(_ image: UIImage, size: CGSize) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            ImageEngine.pdf(image, size: size)
        }.value
    }

    func apply(cardID: String, image: UIImage, recordHistory: Bool = true) async -> ApplyOutcome {
        defer { applyStage = nil }
        func fail(_ message: String) -> ApplyOutcome {
            if recordHistory {
                self.recordHistory(cardID: cardID, action: "更换卡面", ok: false,
                                   snapshot: nil, message: message)
            }
            return ApplyOutcome(ok: false, message: message, snapshot: nil)
        }
        applyStage = "读取目标尺寸…"
        let sizes = await artSizes(cardID: cardID)

        applyStage = "编码 3x 卡面…"
        await Task.yield()
        guard let png3x = await Self.encodePNG(image, size: sizes.threeX) else {
            return fail("图片编码失败，请换一张图片重试。")
        }
        applyStage = "编码 2x 卡面…"
        await Task.yield()
        guard let png2x = await Self.encodePNG(image, size: sizes.twoX) else {
            return fail("图片编码失败，请换一张图片重试。")
        }
        applyStage = "生成 PDF 卡面…"
        await Task.yield()
        guard let pdf = await Self.encodePDF(image, size: sizes.threeX) else {
            return fail("图片编码失败，请换一张图片重试。")
        }

        applyStage = "检查可用空间…"
        let payloadBytes = Int64(png2x.count + png3x.count + pdf.count)
        let required = payloadBytes * 2 + 32 * 1024 * 1024
        let available = availableBytes()
        if available > 0 && available < required {
            let need = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
            let free = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
            return fail("可用空间不足：需要约 \(need)，当前可用 \(free)。请先在“备份管理”清理旧快照。")
        }

        applyStage = "备份原图/快照并写入卡面…"
        let raw: [AnyHashable: Any] = await withCheckedContinuation { cont in
            queue.async {
                let r = hd_wallet_flash_card(cardID, png2x, png3x, pdf)
                cont.resume(returning: r as? [AnyHashable: Any] ?? [:])
            }
        }

        applyStage = "校验并刷新备份信息…"
        let ok = raw.bool("ok")
        if ok {
            invalidateThumbnail(cardID)
            await refreshBackup(cardID)
            if let index = cards.firstIndex(where: { $0.id == cardID }) {
                cards[index].artState = "modified"
                cards[index].lastModified = Date()
            }
            if lastRestoreUndo?.cardID == cardID {
                lastRestoreUndo = nil
            }
            let snapshot = raw.str("snapshot")
            let message = snapshot.isEmpty
                ? "已备份原卡面并写入新卡面"
                : "已保存当前卡面快照并写入新卡面"
            if recordHistory {
                self.recordHistory(cardID: cardID, action: "更换卡面", ok: true,
                                   snapshot: snapshot.isEmpty ? nil : snapshot,
                                   message: nil)
            }
            return ApplyOutcome(ok: true, message: message,
                                snapshot: snapshot.isEmpty ? nil : snapshot)
        }
        let errors = raw["errors"] as? [String] ?? []
        let fallback = raw.str("error")
        var message = Self.localizedErrors(errors, fallback: fallback.isEmpty ? "写入失败" : fallback)
        if raw.bool("rolledBack") {
            message = "写入失败，已自动回滚到原卡面。\n" + message
        }
        return fail(message)
    }

    func applyBatch(items: [(card: WalletCard, image: UIImage)],
                    progress: @MainActor (Int, Int) -> Void) async
        -> (results: [BatchApplyResult], rolledBack: Bool, cancelled: Bool) {
        var results: [BatchApplyResult] = []
        var successes: [(WalletCard, ApplyOutcome)] = []
        var cancelled = false

        for (index, item) in items.enumerated() {
            if Task.isCancelled {
                cancelled = true
                break
            }
            progress(index, items.count)
            let outcome = await apply(cardID: item.card.id, image: item.image, recordHistory: false)
            if outcome.ok {
                successes.append((item.card, outcome))
                results.append(BatchApplyResult(
                    cardID: item.card.id, name: item.card.name, ok: true, message: outcome.message
                ))
            } else {
                results.append(BatchApplyResult(
                    cardID: item.card.id, name: item.card.name, ok: false, message: outcome.message
                ))
                break
            }
        }

        let failed = cancelled || results.contains { !$0.ok }
        var rolledBack = false
        if failed && !successes.isEmpty {
            // Restore every card already changed in this batch to its pre-batch art.
            var rollbackOK = true
            for (card, outcome) in successes.reversed() {
                let rollback: ApplyOutcome
                if let snapshot = outcome.snapshot, !snapshot.isEmpty {
                    rollback = await restoreSnapshot(cardID: card.id, snapshot: snapshot,
                                                     recordUndo: false, recordHistory: false)
                } else {
                    // First-time apply: the pre-batch state is the original backup.
                    rollback = await restore(cardID: card.id, recordUndo: false,
                                             recordHistory: false)
                }
                if let index = results.firstIndex(where: { $0.cardID == card.id }) {
                    if rollback.ok {
                        results[index].rolledBack = true
                    } else {
                        rollbackOK = false
                        results[index].message += "（回滚失败：\(rollback.message)）"
                    }
                }
            }
            rolledBack = rollbackOK
        }

        if !failed {
            for (card, outcome) in successes {
                recordHistory(cardID: card.id, action: "批量更换", ok: true,
                              snapshot: outcome.snapshot, message: nil)
            }
        } else {
            for result in results where !result.ok {
                recordHistory(cardID: result.cardID, action: "批量更换", ok: false,
                              snapshot: nil, message: result.message)
            }
            if !rolledBack {
                for result in results where result.ok && !result.rolledBack {
                    recordHistory(cardID: result.cardID, action: "批量更换", ok: false,
                                  snapshot: nil, message: result.message)
                }
            }
        }

        progress(items.count, items.count)
        return (results, rolledBack, cancelled)
    }

    func restore(cardID: String, recordUndo: Bool = true,
                 recordHistory: Bool = true) async -> ApplyOutcome {
        let raw: [AnyHashable: Any] = await withCheckedContinuation { cont in
            queue.async {
                let r = hd_wallet_restore_card(cardID)
                cont.resume(returning: r as? [AnyHashable: Any] ?? [:])
            }
        }
        let ok = raw.bool("ok")
        if ok {
            invalidateThumbnail(cardID)
            await refreshBackup(cardID)
            if let index = cards.firstIndex(where: { $0.id == cardID }) {
                cards[index].artState = "original"
                cards[index].lastModified = Date()
            }
            let snapshot = raw.str("snapshot")
            if recordUndo, !snapshot.isEmpty {
                let name = cards.first(where: { $0.id == cardID })?.name ?? cardID
                lastRestoreUndo = RestoreUndo(cardID: cardID, cardName: name, snapshot: snapshot)
            }
            if recordHistory {
                self.recordHistory(cardID: cardID, action: "还原原卡面", ok: true,
                                   snapshot: snapshot.isEmpty ? nil : snapshot,
                                   message: nil)
            }
            return ApplyOutcome(ok: true, message: "已恢复原卡面",
                                snapshot: snapshot.isEmpty ? nil : snapshot)
        }
        let errors = raw["errors"] as? [String] ?? []
        let message = Self.localizedErrors(errors, fallback: "还原失败（可能没有备份）")
        if recordHistory {
            self.recordHistory(cardID: cardID, action: "还原原卡面", ok: false,
                               snapshot: nil, message: message)
        }
        return ApplyOutcome(ok: false, message: message, snapshot: nil)
    }

    // MARK: - Backup management

    var walletBackupDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return docs.appendingPathComponent("WalletBackup", isDirectory: true)
    }

    nonisolated static func safeToken(_ cardID: String) -> String {
        cardID
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "_")
    }

    func safeToken(_ cardID: String) -> String {
        Self.safeToken(cardID)
    }

    nonisolated private static func isArtName(_ name: String) -> Bool {
        ["cardBackgroundCombined", "background", "diffuse", "strip"].contains {
            name.hasPrefix($0)
        }
    }

    func loadBackups() -> [BackupEntry] {
        Self.scanBackups(root: walletBackupDirectory, cards: cards)
    }

    /// Scan the backup directory off the main thread, then return the mapped entries.
    func loadBackupsAsync() async -> [BackupEntry] {
        let root = walletBackupDirectory
        let snapshot = cards
        return await Task.detached(priority: .userInitiated) {
            Self.scanBackups(root: root, cards: snapshot)
        }.value
    }

    nonisolated private static func scanBackups(root: URL, cards: [WalletCard]) -> [BackupEntry] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var entries: [BackupEntry] = []
        for dir in dirs {
            let values = try? dir.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            guard values?.isDirectory == true else { continue }
            let safeID = dir.lastPathComponent
            let files = (try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            )) ?? []

            var count = 0
            var total = 0
            for file in files {
                guard isArtName(file.lastPathComponent) else { continue }
                let fv = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard fv?.isRegularFile == true else { continue }
                count += 1
                total += fv?.fileSize ?? 0
            }
            guard count > 0 else { continue }

            let metaURL = dir.appendingPathComponent("cardface-meta.json")
            let meta: [String: Any]? = {
                guard let data = try? Data(contentsOf: metaURL),
                      let obj = try? JSONSerialization.jsonObject(with: data),
                      let dict = obj as? [String: Any] else { return nil }
                return dict
            }()
            let card = cards.first { safeToken($0.id) == safeID }
            let metaCardID = meta?["cardID"] as? String
            let cardID = card?.id ?? metaCardID ?? safeID
            let metaName = meta?["name"] as? String
            let displayName = card?.name ?? metaName
                ?? "未知卡片 · \(safeID.prefix(8))…"

            if let card, meta == nil {
                writeBackupMetadata(card: card, safeID: safeID, root: root)
            }

            entries.append(BackupEntry(
                id: safeID,
                cardID: cardID,
                name: displayName,
                fileCount: count,
                totalSize: total,
                modified: values?.contentModificationDate,
                versions: scanVersions(dir),
                isMatched: card != nil
            ))
        }
        return entries.sorted {
            let left = $0.modified ?? .distantPast
            let right = $1.modified ?? .distantPast
            if left != right { return left > right }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    nonisolated private static func writeBackupMetadata(card: WalletCard, safeID: String, root: URL) {
        let dir = root.appendingPathComponent(safeID, isDirectory: true)
        let payload: [String: Any] = [
            "cardID": card.id,
            "name": card.name,
            "organization": card.organization,
            "updatedAt": Date().timeIntervalSince1970
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        try? data.write(to: dir.appendingPathComponent("cardface-meta.json"), options: .atomic)
    }

    nonisolated private static func scanVersions(_ cardDir: URL) -> [BackupVersion] {
        let fm = FileManager.default
        let snapshots = cardDir.appendingPathComponent("snapshots", isDirectory: true)
        guard let dirs = try? fm.contentsOfDirectory(
            at: snapshots,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var versions: [BackupVersion] = []
        for dir in dirs {
            let values = try? dir.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            guard values?.isDirectory == true else { continue }
            let files = (try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            var count = 0
            var total = 0
            for file in files {
                let fv = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard fv?.isRegularFile == true else { continue }
                count += 1
                total += fv?.fileSize ?? 0
            }
            guard count > 0 else { continue }
            versions.append(BackupVersion(
                id: dir.lastPathComponent,
                fileCount: count,
                totalSize: total,
                modified: values?.contentModificationDate
            ))
        }
        return versions.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
    }

    func exportBackupsData() -> Data? {
        let entries = loadBackups()
        guard !entries.isEmpty else { return nil }
        let fm = FileManager.default
        var archiveCards: [BackupArchiveCard] = []

        for entry in entries {
            let dir = walletBackupDirectory.appendingPathComponent(entry.id, isDirectory: true)
            let files = (try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            var payload: [String: Data] = [:]
            for file in files {
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                if let data = try? Data(contentsOf: file) {
                    payload[file.lastPathComponent] = data
                }
            }
            let snapshots = dir.appendingPathComponent("snapshots", isDirectory: true)
            let snapshotDirs = (try? fm.contentsOfDirectory(
                at: snapshots,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            var versions: [BackupArchiveVersion] = []
            for snapshot in snapshotDirs {
                guard (try? snapshot.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let snapFiles = (try? fm.contentsOfDirectory(
                    at: snapshot,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
                var snapPayload: [String: Data] = [:]
                for file in snapFiles {
                    guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                    if let data = try? Data(contentsOf: file) {
                        snapPayload[file.lastPathComponent] = data
                    }
                }
                if !snapPayload.isEmpty {
                    versions.append(BackupArchiveVersion(name: snapshot.lastPathComponent, files: snapPayload))
                }
            }
            archiveCards.append(BackupArchiveCard(
                safeID: entry.id,
                cardID: entry.cardID,
                files: payload,
                versions: versions
            ))
        }

        let archive = BackupArchive(version: 1, exportedAt: Date(), cards: archiveCards)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(archive)
    }

    func importBackupsData(_ data: Data) -> (Bool, String) {
        guard data.count < 256 * 1024 * 1024 else {
            return (false, "备份文件过大（>256MB）。")
        }
        guard let archive = try? PropertyListDecoder().decode(BackupArchive.self, from: data) else {
            return (false, "无法识别这个备份文件。")
        }

        let fm = FileManager.default
        try? fm.createDirectory(at: walletBackupDirectory, withIntermediateDirectories: true)
        let staging = walletBackupDirectory.appendingPathComponent(
            ".import-\(UUID().uuidString)", isDirectory: true
        )
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            return (false, "无法创建临时导入目录。")
        }
        defer { try? fm.removeItem(at: staging) }

        func safeName(_ name: String) -> Bool {
            !name.isEmpty && !name.contains("/") && !name.contains("..")
        }

        func countFiles(_ dir: URL) -> Int {
            let files = (try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            return files.reduce(0) { partial, file in
                let values = try? file.resourceValues(forKeys: [.isRegularFileKey])
                return partial + (values?.isRegularFile == true ? 1 : 0)
            }
        }

        var invalid = 0
        var stagedFiles = 0
        for card in archive.cards {
            guard safeName(card.safeID) else { invalid += 1; continue }
            let stagedCard = staging.appendingPathComponent(card.safeID, isDirectory: true)
            try? fm.createDirectory(at: stagedCard, withIntermediateDirectories: true)

            for (name, fileData) in card.files {
                guard safeName(name), !fileData.isEmpty,
                      fileData.count <= 64 * 1024 * 1024 else {
                    invalid += 1
                    continue
                }
                let dst = stagedCard.appendingPathComponent(name)
                guard !fm.fileExists(atPath: dst.path) else { continue }
                do {
                    try fileData.write(to: dst, options: .atomic)
                    stagedFiles += 1
                } catch {
                    invalid += 1
                }
            }

            for version in card.versions ?? [] {
                guard safeName(version.name) else { invalid += 1; continue }
                let stagedVersion = stagedCard
                    .appendingPathComponent("snapshots", isDirectory: true)
                    .appendingPathComponent(version.name, isDirectory: true)
                try? fm.createDirectory(at: stagedVersion, withIntermediateDirectories: true)
                for (name, fileData) in version.files {
                    guard safeName(name), !fileData.isEmpty,
                          fileData.count <= 64 * 1024 * 1024 else {
                        invalid += 1
                        continue
                    }
                    let dst = stagedVersion.appendingPathComponent(name)
                    guard !fm.fileExists(atPath: dst.path) else { continue }
                    do {
                        try fileData.write(to: dst, options: .atomic)
                        stagedFiles += 1
                    } catch {
                        invalid += 1
                    }
                }
            }
        }

        guard stagedFiles > 0 else {
            return (false, invalid > 0 ? "备份内容无效，未导入任何文件。" : "没有可导入的备份文件。")
        }

        // Move validated staging content into place. Existing files are never overwritten.
        var added = 0
        var skipped = 0
        let stagedCards = (try? fm.contentsOfDirectory(
            at: staging, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        for stagedCard in stagedCards {
            let values = try? stagedCard.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else { continue }
            let dstCard = walletBackupDirectory.appendingPathComponent(stagedCard.lastPathComponent,
                                                                     isDirectory: true)
            if !fm.fileExists(atPath: dstCard.path) {
                do {
                    try fm.moveItem(at: stagedCard, to: dstCard)
                    added += countFiles(dstCard)
                    continue
                } catch {
                    invalid += 1
                    continue
                }
            }

            let items = (try? fm.contentsOfDirectory(
                at: stagedCard, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for item in items {
                let name = item.lastPathComponent
                if name == "snapshots" {
                    let versions = (try? fm.contentsOfDirectory(
                        at: item, includingPropertiesForKeys: [.isDirectoryKey],
                        options: [.skipsHiddenFiles]
                    )) ?? []
                    let dstSnapshots = dstCard.appendingPathComponent("snapshots", isDirectory: true)
                    try? fm.createDirectory(at: dstSnapshots, withIntermediateDirectories: true)
                    for version in versions {
                        let dstVersion = dstSnapshots.appendingPathComponent(version.lastPathComponent,
                                                                            isDirectory: true)
                        if fm.fileExists(atPath: dstVersion.path) {
                            skipped += countFiles(version)
                            continue
                        }
                        do {
                            try fm.moveItem(at: version, to: dstVersion)
                            added += countFiles(dstVersion)
                        } catch {
                            invalid += 1
                        }
                    }
                    continue
                }

                let dst = dstCard.appendingPathComponent(name)
                if fm.fileExists(atPath: dst.path) {
                    skipped += 1
                    continue
                }
                do {
                    try fm.moveItem(at: item, to: dst)
                    added += 1
                } catch {
                    invalid += 1
                }
            }
        }

        guard added > 0 || skipped > 0 else {
            return (false, "没有可导入的备份文件。")
        }
        var message = "导入完成：新增 \(added) 个文件"
        if skipped > 0 { message += "，跳过已存在 \(skipped) 个" }
        if invalid > 0 { message += "，忽略无效 \(invalid) 个" }
        return (true, message)
    }

    @discardableResult
    func deleteBackup(_ entry: BackupEntry) -> Bool {
        do {
            try FileManager.default.removeItem(
                at: walletBackupDirectory.appendingPathComponent(entry.id)
            )
            return true
        } catch {
            return false
        }
    }

    func restoreSnapshot(cardID: String, snapshot: String,
                         recordUndo: Bool = true,
                         recordHistory: Bool = true) async -> ApplyOutcome {
        let raw: [AnyHashable: Any] = await withCheckedContinuation { cont in
            queue.async {
                let r = hd_wallet_restore_snapshot(cardID, snapshot)
                cont.resume(returning: r as? [AnyHashable: Any] ?? [:])
            }
        }
        let ok = raw.bool("ok")
        if ok {
            invalidateThumbnail(cardID)
            await refreshBackup(cardID)
            if let index = cards.firstIndex(where: { $0.id == cardID }) {
                cards[index].artState = "modified"
                cards[index].lastModified = Date()
            }
            let previous = raw.str("previousSnapshot")
            if recordUndo, !previous.isEmpty {
                let name = cards.first(where: { $0.id == cardID })?.name ?? cardID
                lastRestoreUndo = RestoreUndo(cardID: cardID, cardName: name,
                                              snapshot: previous)
            }
            if recordHistory {
                self.recordHistory(cardID: cardID, action: "还原快照", ok: true,
                                   snapshot: previous.isEmpty ? nil : previous,
                                   message: nil)
            }
            return ApplyOutcome(ok: true, message: "已还原到快照 \(snapshot)",
                                snapshot: previous.isEmpty ? nil : previous)
        }
        let errors = raw["errors"] as? [String] ?? []
        let fallback = raw.str("error")
        let message = Self.localizedErrors(errors,
                                           fallback: fallback.isEmpty ? "还原快照失败" : fallback)
        if recordHistory {
            self.recordHistory(cardID: cardID, action: "还原快照", ok: false,
                               snapshot: nil, message: message)
        }
        return ApplyOutcome(ok: false, message: message, snapshot: nil)
    }

    func undoLastRestore() async -> ApplyOutcome {
        guard let undo = lastRestoreUndo else {
            return ApplyOutcome(ok: false, message: "没有可撤销的还原操作。", snapshot: nil)
        }
        lastRestoreUndo = nil
        let outcome = await restoreSnapshot(cardID: undo.cardID, snapshot: undo.snapshot,
                                            recordUndo: false, recordHistory: false)
        if outcome.ok {
            recordHistory(cardID: undo.cardID, action: "撤销还原", ok: true,
                          snapshot: outcome.snapshot,
                          message: "已撤销到还原前卡面")
        } else {
            recordHistory(cardID: undo.cardID, action: "撤销还原", ok: false,
                          snapshot: nil, message: outcome.message)
        }
        lastRestoreUndo = nil
        return outcome
    }

    /// Restore an unmatched backup (or one of its snapshots) into a card the user selects.
    func restoreBackup(_ entry: BackupEntry, snapshot: String? = nil,
                       to card: WalletCard, recordHistory: Bool = true) async -> ApplyOutcome {
        let raw: [AnyHashable: Any] = await withCheckedContinuation { cont in
            queue.async {
                let r = hd_wallet_restore_backup_to_card(entry.id, snapshot ?? "", card.id)
                cont.resume(returning: r as? [AnyHashable: Any] ?? [:])
            }
        }
        let ok = raw.bool("ok")
        if ok {
            invalidateThumbnail(card.id)
            await refreshBackup(card.id)
            if let index = cards.firstIndex(where: { $0.id == card.id }) {
                cards[index].artState = "modified"
                cards[index].lastModified = Date()
            }
            let previous = raw.str("previousSnapshot")
            if !previous.isEmpty {
                lastRestoreUndo = RestoreUndo(cardID: card.id, cardName: card.name,
                                              snapshot: previous)
            }
            let what = snapshot.map { "快照 \($0)" } ?? "备份"
            if recordHistory {
                self.recordHistory(cardID: card.id, action: "关联备份还原", ok: true,
                                   snapshot: previous.isEmpty ? nil : previous,
                                   message: what)
            }
            return ApplyOutcome(ok: true, message: "已把\(what)还原到 \(card.name)",
                                snapshot: previous.isEmpty ? nil : previous)
        }
        let errors = raw["errors"] as? [String] ?? []
        let fallback = raw.str("error")
        let message = Self.localizedErrors(errors,
                                           fallback: fallback.isEmpty ? "备份还原失败" : fallback)
        if recordHistory {
            self.recordHistory(cardID: card.id, action: "关联备份还原", ok: false,
                               snapshot: nil, message: message)
        }
        return ApplyOutcome(ok: false, message: message, snapshot: nil)
    }

    @discardableResult
    func pruneSnapshots(keep: Int = 3) -> (removed: Int, freed: Int64) {
        var removed = 0
        var freed: Int64 = 0
        for entry in loadBackups() {
            let newestFirst = entry.versions.sorted {
                ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast)
            }
            for version in newestFirst.dropFirst(max(keep, 0)) {
                guard deleteSnapshot(entry, version: version) else { continue }
                removed += 1
                freed += Int64(version.totalSize)
            }
        }
        return (removed, freed)
    }

    @discardableResult
    func deleteSnapshot(_ entry: BackupEntry, version: BackupVersion) -> Bool {
        let url = walletBackupDirectory
            .appendingPathComponent(entry.id, isDirectory: true)
            .appendingPathComponent("snapshots", isDirectory: true)
            .appendingPathComponent(version.id, isDirectory: true)
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return false
        }
    }

    private func refreshBackup(_ cardID: String) async {
        let raw: [AnyHashable: Any] = await withCheckedContinuation { cont in
            queue.async {
                let r = hd_wallet_backup_info(cardID)
                cont.resume(returning: r as? [AnyHashable: Any] ?? [:])
            }
        }
        if let idx = cards.firstIndex(where: { $0.id == cardID }) {
            cards[idx].hasBackup = raw.bool("hasBackup")
        }
    }

    private func thumbnailURL(_ cardID: String) -> URL {
        let safe = cardID
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "_")
        return thumbnailDirectory.appendingPathComponent(safe + ".png")
    }

    nonisolated private static func isTransient(_ dict: [AnyHashable: Any]) -> Bool {
        let combined = (dict.str("error") + " " + dict.str("detail") + " " + dict.str("stage")).lowercased()
        return combined.contains("4097") || combined.contains("no reply") ||
               combined.contains("interrupt") || combined.contains("carrier") ||
               combined.contains("voiceshortcuts") || combined.contains("grant")
    }

    nonisolated private static func localizedBridgeMessage(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "操作失败" }
        let lower = value.lowercased()
        if lower.contains("rollback") { return "回滚到操作前状态失败" }
        if lower.contains("snapshot") && lower.contains("read") { return "读取卡面快照失败" }
        if lower.contains("snapshot") { return "保存当前卡面快照失败" }
        if lower.contains("backup") && lower.contains("read") { return "读取原卡面备份失败" }
        if lower.contains("backup") { return "备份原卡面失败" }
        if lower.contains("verify") { return "写入后校验失败" }
        if lower.contains("rename") { return "替换卡面文件失败" }
        if lower.contains("write") { return "写入卡面文件失败" }
        if lower.contains("read") { return "读取卡面文件失败" }
        if lower.contains("grant") { return "无法取得钱包文件访问权限" }
        if lower.contains("permission") || lower.contains("denied") || lower.contains("not permitted") {
            return "没有文件访问权限"
        }
        if lower.contains("no such file") { return "文件不存在" }
        if lower.contains("no-backup") { return "没有可用备份" }
        if lower.contains("no-snapshot") { return "没有可用快照" }
        if lower.contains("no-art-files") { return "没有找到可替换的卡面文件" }
        if lower.contains("not-a-directory") { return "钱包卡面目录不存在" }
        if lower.contains("input") { return "参数错误" }
        return value
    }

    nonisolated private static func localizedErrors(_ errors: [String], fallback: String) -> String {
        let mapped = errors.map(localizedBridgeMessage)
        if !mapped.isEmpty { return mapped.joined(separator: "\n") }
        return localizedBridgeMessage(fallback)
    }

    nonisolated private static func friendlyError(_ dict: [AnyHashable: Any]) -> String {
        let raw = dict.str("error")
        let detail = dict.str("detail")
        let stage = dict.str("stage")
        let base = raw.isEmpty ? (detail.isEmpty ? "扫描失败" : detail) : raw

        if !SignatureIdentity.canScan {
            return "签名身份不匹配：\(SignatureIdentity.statusText)\n请把 IPA 的应用标识（Bundle ID）改成签名描述文件的 App ID（或使用通配符）后重新签名。匹配的 Ad Hoc 也可尝试；Apple Development 更稳。不要用 LiveContainer。\n\n\(base)"
        }

        let combined = (raw + " " + detail + " " + stage).lowercased()
        if combined.contains("4097") || combined.contains("no reply") ||
            combined.contains("interrupt") || combined.contains("carrier") {
            return "siriactionsd 连接被中断/不可用。\n请强退应用、重启手机后再试；确认应用标识与签名 App ID 匹配且独立安装；Ad Hoc 可先尝试，仍失败请换 Apple Development。\n\n\(base)"
        }
        if stage.contains("grant") {
            return "无法取得钱包文件访问权限。\n漏洞可能已被修补，或签名/系统状态异常。\n\n\(base)"
        }
        return base
    }
}
