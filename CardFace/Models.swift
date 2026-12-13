import Foundation

struct WalletCard: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let organization: String
    let passTypeIdentifier: String
    let artFiles: [String]
    let hasCache: Bool
    var hasBackup: Bool
    let backupCount: Int
    let isModifiable: Bool
    var artState: String
    var lastModified: Date?

    init(dict: [AnyHashable: Any]) {
        self.id = dict.str("id")
        self.name = dict.str("name").isEmpty ? dict.str("id") : dict.str("name")
        self.organization = dict.str("organization")
        self.passTypeIdentifier = dict.str("passTypeIdentifier")
        self.artFiles = dict["artFiles"] as? [String] ?? []
        self.hasCache = dict.bool("hasCache")
        self.hasBackup = dict.bool("hasBackup")
        self.backupCount = dict["backupCount"] as? Int ?? 0
        self.isModifiable = dict["isModifiable"] == nil ? true : dict.bool("isModifiable")
        let state = dict.str("artState")
        self.artState = state.isEmpty ? (self.hasBackup ? "modified" : "unknown") : state
        let stamp = (dict["lastModified"] as? NSNumber)?.doubleValue ?? 0
        self.lastModified = stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
    }

    var isModified: Bool { artState == "modified" }

    var isTransit: Bool {
        let haystack = (name + " " + organization + " " + passTypeIdentifier).lowercased()
        let keywords = ["交通卡", "交通联合", "公共交通", "通卡", "一卡通", "畅通", "互联互通",
                        "地铁", "公交", "运输", "suica", "pasmo", "icoca", "octopus",
                        "transit", "metro"]
        return keywords.contains { haystack.contains($0) }
    }

    /// Apple Card / Apple Cash use dynamic Metal rendering; static card art cannot replace them.
    var isDynamicCard: Bool {
        let haystack = (name + " " + organization + " " + passTypeIdentifier).lowercased()
        return haystack.contains("apple card") || haystack.contains("apple cash") ||
               passTypeIdentifier == "paymentpass.com.apple" ||
               passTypeIdentifier == "paymentpass.com.apple.card"
    }

    var has3x: Bool { artFiles.contains("cardBackgroundCombined@3x.png") }
    var hasPDF: Bool { artFiles.contains("cardBackgroundCombined.pdf") }
    var has2x: Bool { artFiles.contains("cardBackgroundCombined@2x.png") }
}

extension Dictionary where Key == AnyHashable {
    func str(_ key: String) -> String { self[key] as? String ?? "" }
    func bool(_ key: String) -> Bool {
        if let n = self[key] as? NSNumber { return n.boolValue }
        return self[key] as? Bool ?? false
    }
    func int(_ key: String) -> Int {
        if let n = self[key] as? NSNumber { return n.intValue }
        return self[key] as? Int ?? 0
    }
}

struct AlertItem: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    var actionTitle: String?
    var destructive: Bool
    var action: (() -> Void)?

    init(title: String, message: String, actionTitle: String? = nil,
         destructive: Bool = false, action: (() -> Void)? = nil) {
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.destructive = destructive
        self.action = action
    }
}

struct ApplyOutcome {
    let ok: Bool
    let message: String
    let snapshot: String?
}

struct BatchApplyResult: Identifiable {
    let id = UUID()
    let cardID: String
    let name: String
    let ok: Bool
    var message: String
    var rolledBack = false
}

struct RestoreUndo: Identifiable {
    let id = UUID()
    let cardID: String
    let cardName: String
    let snapshot: String
}

enum HealthStatus {
    case ok
    case warning
    case error
}

struct HealthCheckItem: Identifiable {
    let id = UUID()
    let title: String
    let status: HealthStatus
    let detail: String
}

struct ChangeRecord: Codable, Identifiable {
    var id = UUID()
    let date: Date
    let cardID: String
    let cardName: String
    let action: String
    let ok: Bool
    let snapshot: String?
    let message: String?
}

enum AppVersion {
    static var short: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }
    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }
    static var display: String { "v\(short) (Build \(build))" }
    static var authorLine: String { "作者：banbo · \(display)" }
}

enum AppFormat {
    static func dateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter.string(from: date)
    }
}

struct BackupVersion: Identifiable, Sendable {
    let id: String          // snapshot directory name
    let fileCount: Int
    let totalSize: Int
    let modified: Date?
}

struct BackupEntry: Identifiable, Sendable {
    let id: String          // safe backup directory name
    let cardID: String?
    let name: String
    let fileCount: Int
    let totalSize: Int
    let modified: Date?
    let versions: [BackupVersion]
    let isMatched: Bool     // matches a card in the current Wallet scan

    var totalSizeWithVersions: Int {
        totalSize + versions.reduce(0) { $0 + $1.totalSize }
    }
}

struct BackupArchive: Codable {
    var version: Int = 1
    var exportedAt: Date = Date()
    var cards: [BackupArchiveCard]
}

struct BackupArchiveVersion: Codable {
    var name: String
    var files: [String: Data]
}

struct BackupArchiveCard: Codable {
    var safeID: String
    var cardID: String?
    var files: [String: Data]
    var versions: [BackupArchiveVersion]?
}
