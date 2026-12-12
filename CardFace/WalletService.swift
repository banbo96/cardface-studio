import Foundation
import UIKit

@MainActor
final class WalletService: ObservableObject {
    @Published var cards: [WalletCard] = []
    @Published var isScanning = false
    @Published var status = "尚未扫描"
    @Published var errorMessage: String?
    @Published var log: [String] = []
    @Published var thumbnailRevision = 0

    private let queue = DispatchQueue(label: "cardface.wallet.bridge")
    private let thumbnailCache = NSCache<NSString, UIImage>()
    private let thumbnailDirectory: URL
    private static var loggerInstalled = false

    init() {
        thumbnailCache.countLimit = 64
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
    }

    func recentLog(_ count: Int = 8) -> String {
        log.suffix(count).joined(separator: "\n")
    }

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        errorMessage = nil
        status = "正在连接 Wallet / 扫描卡片…"
        let scanStart = Date()

        queue.async {
            // Always reconnect: a previous siriactionsd interruption can leave a
            // dead NSXPCConnection cached, making every retry fail with 4097.
            hd_forget_connection()
            var raw = hd_wallet_list_cards()
            var dict = raw as? [AnyHashable: Any] ?? [:]
            var retried = false

            if !dict.bool("ok"), SignatureIdentity.canScan, Self.isTransient(dict) {
                retried = true
                hd_forget_connection()
                raw = hd_wallet_list_cards()
                dict = raw as? [AnyHashable: Any] ?? [:]
            }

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
                if retried {
                    self.log.append("扫描连接中断，已自动重连重试一次。")
                }
                if ok {
                    self.cards = parsed
                    self.status = parsed.isEmpty
                        ? "未发现可换卡面的银行卡/交通卡"
                        : "已发现 \(parsed.count) 张可换卡面的卡 · \(String(format: "%.1f", elapsed))s"
                    if ProcessInfo.processInfo.environment["CARDFACE_DEBUG"] == "1" {
                        let summary: [String: Any] = [
                            "ok": true,
                            "count": parsed.count,
                            "elapsed": elapsed,
                            "retried": retried,
                            "cards": parsed.map {
                                [
                                    "name": $0.name,
                                    "organization": $0.organization,
                                    "transit": $0.isTransit,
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
        let image = ImageEngine.thumbnail(full, size: CGSize(width: 320, height: 202))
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
        thumbnailRevision += 1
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

    func apply(cardID: String, image: UIImage) async -> (Bool, String) {
        let sizes = await artSizes(cardID: cardID)
        guard let png3x = ImageEngine.resizedPNG(image, size: sizes.threeX),
              let png2x = ImageEngine.resizedPNG(image, size: sizes.twoX),
              let pdf = ImageEngine.pdf(image, size: sizes.threeX) else {
            return (false, "图片编码失败，请换一张图片重试。")
        }

        let raw: [AnyHashable: Any] = await withCheckedContinuation { cont in
            queue.async {
                let r = hd_wallet_flash_card(cardID, png2x, png3x, pdf)
                cont.resume(returning: r as? [AnyHashable: Any] ?? [:])
            }
        }

        let ok = raw.bool("ok")
        if ok {
            invalidateThumbnail(cardID)
            await refreshBackup(cardID)
            return (true, "已备份原卡面并写入新卡面")
        }
        let errors = raw["errors"] as? [String] ?? []
        let fallback = raw.str("error")
        var message = errors.isEmpty ? (fallback.isEmpty ? "写入失败" : fallback) : errors.joined(separator: "\n")
        if raw.bool("rolledBack") {
            message = "写入失败，已自动回滚到原卡面。\n" + message
        }
        return (false, message)
    }

    func applyBatch(cardIDs: [String], image: UIImage,
                    progress: @MainActor (Int, Int) -> Void) async -> (Int, [String]) {
        var success = 0
        var failures: [String] = []
        for (index, cardID) in cardIDs.enumerated() {
            progress(index, cardIDs.count)
            let (ok, message) = await apply(cardID: cardID, image: image)
            if ok {
                success += 1
            } else {
                failures.append("\(cardID)：\(message)")
            }
        }
        progress(cardIDs.count, cardIDs.count)
        return (success, failures)
    }

    func restore(cardID: String) async -> (Bool, String) {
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
            return (true, "已恢复原卡面")
        }
        let errors = raw["errors"] as? [String] ?? []
        return (false, errors.isEmpty ? "还原失败（可能没有备份）" : errors.joined(separator: "\n"))
    }

    // MARK: - Backup management

    var walletBackupDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return docs.appendingPathComponent("WalletBackup", isDirectory: true)
    }

    func safeToken(_ cardID: String) -> String {
        cardID
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "_")
    }

    func loadBackups() -> [BackupEntry] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: walletBackupDirectory,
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
                let fv = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard fv?.isRegularFile == true else { continue }
                count += 1
                total += fv?.fileSize ?? 0
            }
            guard count > 0 else { continue }

            let card = cards.first { safeToken($0.id) == safeID }
            entries.append(BackupEntry(
                id: safeID,
                cardID: card?.id,
                name: card?.name ?? safeID,
                fileCount: count,
                totalSize: total,
                modified: values?.contentModificationDate,
                versions: loadVersions(dir)
            ))
        }
        return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func loadVersions(_ cardDir: URL) -> [BackupVersion] {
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

        var added = 0
        var skipped = 0
        var invalid = 0
        for card in archive.cards {
            guard !card.safeID.isEmpty,
                  !card.safeID.contains("/"),
                  !card.safeID.contains("..") else { invalid += 1; continue }
            let dir = walletBackupDirectory.appendingPathComponent(card.safeID, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

            for (name, fileData) in card.files {
                guard !name.isEmpty, !name.contains("/"), !name.contains("..") else {
                    invalid += 1
                    continue
                }
                let dst = dir.appendingPathComponent(name)
                if fm.fileExists(atPath: dst.path) {
                    skipped += 1
                    continue
                }
                if (try? fileData.write(to: dst)) != nil {
                    added += 1
                } else {
                    invalid += 1
                }
            }

            for version in card.versions ?? [] {
                guard !version.name.isEmpty,
                      !version.name.contains("/"),
                      !version.name.contains("..") else { invalid += 1; continue }
                let versionDir = dir.appendingPathComponent("snapshots", isDirectory: true)
                    .appendingPathComponent(version.name, isDirectory: true)
                try? fm.createDirectory(at: versionDir, withIntermediateDirectories: true)
                for (name, fileData) in version.files {
                    guard !name.isEmpty, !name.contains("/"), !name.contains("..") else {
                        invalid += 1
                        continue
                    }
                    let dst = versionDir.appendingPathComponent(name)
                    if fm.fileExists(atPath: dst.path) {
                        skipped += 1
                        continue
                    }
                    if (try? fileData.write(to: dst)) != nil {
                        added += 1
                    } else {
                        invalid += 1
                    }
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

    func restoreSnapshot(cardID: String, snapshot: String) async -> (Bool, String) {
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
            return (true, "已还原到快照 \(snapshot)")
        }
        let errors = raw["errors"] as? [String] ?? []
        let fallback = raw.str("error")
        return (false, errors.isEmpty ? (fallback.isEmpty ? "还原快照失败" : fallback)
                                      : errors.joined(separator: "\n"))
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

    nonisolated private static func friendlyError(_ dict: [AnyHashable: Any]) -> String {
        let raw = dict.str("error")
        let detail = dict.str("detail")
        let stage = dict.str("stage")
        let base = raw.isEmpty ? (detail.isEmpty ? "扫描失败" : detail) : raw

        if !SignatureIdentity.canScan {
            return "签名身份不匹配：\(SignatureIdentity.statusText)\n请把 IPA 的 Bundle ID 改成签名 profile 的 App ID（或使用 wildcard）后重新签名。匹配的 Ad Hoc 也可尝试；Apple Development 更稳。不要用 LiveContainer。\n\n\(base)"
        }

        let combined = (raw + " " + detail + " " + stage).lowercased()
        if combined.contains("4097") || combined.contains("no reply") ||
            combined.contains("interrupt") || combined.contains("carrier") {
            return "siriactionsd 连接被中断/不可用。\n请强退 App、重启手机后再试；确认 Bundle ID 与 App ID 匹配且独立安装；Ad Hoc 可先尝试，仍失败请换 Apple Development。\n\n\(base)"
        }
        if stage.contains("grant") {
            return "无法取得 Wallet 文件访问权限。\n漏洞可能已被修补，或签名/系统状态异常。\n\n\(base)"
        }
        return base
    }
}
