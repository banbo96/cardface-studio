import Foundation

/// Runtime view of the app's signing identity, for troubleshooting re-signing.
enum SignatureIdentity {
    static var bundleID: String { Bundle.main.bundleIdentifier ?? "—" }

    static var appID: String {
        let value = hd_entitlement_value("application-identifier") ?? ""
        return value.isEmpty ? "—" : value
    }

    static var teamID: String {
        let value = hd_entitlement_value("com.apple.developer.team-identifier") ?? ""
        return value.isEmpty ? "—" : value
    }

    static var getTaskAllow: Bool {
        let value = (hd_entitlement_value("get-task-allow") ?? "").lowercased()
        return value == "true" || value == "1"
    }

    static var isWildcard: Bool { appID.hasSuffix(".*") }

    /// application-identifier is normally TEAM.<bundleID>; wildcard is TEAM.*.
    static var appIDMatchesBundle: Bool {
        guard appID != "—" else { return false }
        if isWildcard { return true }
        guard let dot = appID.firstIndex(of: ".") else { return false }
        let suffix = String(appID[appID.index(after: dot)...])
        return suffix == bundleID
    }

    enum StatusLevel {
        case ok
        case warning
        case error
    }

    /// Hard requirement for the siriactionsd bookmark path. Tested on iOS 27.2.1:
    /// a matching Ad Hoc profile (get-task-allow=false) can scan, while a bundle
    /// ID/App ID mismatch fails even with a development profile.
    static var canScan: Bool { appIDMatchesBundle }

    /// Ideal state: matching App ID and a development profile.
    static var statusOK: Bool { canScan && getTaskAllow }

    static var statusLevel: StatusLevel {
        if !canScan { return .error }
        return getTaskAllow ? .ok : .warning
    }

    static var statusText: String {
        switch statusLevel {
        case .ok:
            return "签名身份正常（开发签名）"
        case .warning:
            return "App ID 已匹配（Ad Hoc/非开发签名，可尝试扫描）"
        case .error:
            return "Bundle ID 与 App ID 不匹配"
        }
    }

    static var diagnosticText: String {
        """
        Bundle ID: \(bundleID)
        App ID: \(appID)
        Team: \(teamID)
        get-task-allow: \(getTaskAllow ? "是" : "否")
        Bundle/App ID 匹配: \(appIDMatchesBundle ? "是" : "否")
        可扫描: \(canScan ? "是" : "否")
        状态: \(statusText)
        """
    }

}
