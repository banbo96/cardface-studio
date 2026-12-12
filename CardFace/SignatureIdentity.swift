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

    static var statusOK: Bool { appIDMatchesBundle && getTaskAllow }

    static var statusText: String {
        if appIDMatchesBundle && getTaskAllow {
            return "签名身份正常（开发签名）"
        }
        if !appIDMatchesBundle {
            return "Bundle ID 与 App ID 不匹配"
        }
        return "get-task-allow=否（分发/Ad Hoc 或非调试签名）"
    }

    static var diagnosticText: String {
        """
        Bundle ID: \(bundleID)
        App ID: \(appID)
        Team: \(teamID)
        get-task-allow: \(getTaskAllow ? "是" : "否")
        Bundle/App ID 匹配: \(appIDMatchesBundle ? "是" : "否")
        状态: \(statusText)
        """
    }

}
