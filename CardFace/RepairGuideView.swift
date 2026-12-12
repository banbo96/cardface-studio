import SwiftUI
import UIKit

struct RepairGuideView: View {
    @ObservedObject var service: WalletService
    @State private var copied = false

    var body: some View {
        List {
            Section("当前状态") {
                LabeledContent("签名", value: SignatureIdentity.statusText)
                LabeledContent("应用标识（Bundle ID）", value: SignatureIdentity.bundleID)
                LabeledContent("签名 App ID", value: SignatureIdentity.appID)
                LabeledContent("扫描状态", value: service.status)
                if let error = service.errorMessage, !error.isEmpty {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }

            Section("按失败原因处理") {
                guide(
                    title: "签名身份不匹配",
                    symptom: "提示 应用标识与签名 App ID 不匹配，或 XPC 直接 4097。",
                    steps: [
                        "确认 IPA 的 CFBundleIdentifier 与签名描述文件的 App ID 一致。",
                        "不一致时用 scripts/set-bundle-id.sh 改一份 IPA 副本，不要改工程默认值。",
                        "重签后确认 application-identifier 为 TEAM.<bundleID>。",
                        "匹配的 Ad Hoc 可先尝试；仍失败请改用 Apple Development。"
                    ]
                )

                guide(
                    title: "连接中断（4097 / 无响应）",
                    summary: "XPC 连接被中断或复用了死连接。",
                    steps: [
                        "强退本应用，再重新打开。",
                        "重启手机，清掉卡住的 siriactionsd 状态。",
                        "确认签名身份匹配，且没有使用 LiveContainer。",
                        "仍失败时运行一键体检，查看写入探针阶段。"
                    ]
                )

                guide(
                    title: "无法取得 Passes 权限",
                    symptom: "授权 / 书签阶段失败，无法读写 钱包卡面目录。",
                    steps: [
                        "确认 应用是独立安装，不是 LiveContainer guest。",
                        "确认描述文件的签名 App ID 与应用标识匹配。",
                        "强退应用、重启手机后再试。",
                        "如果写入探针也失败，可能是系统已修补 hotd0g。"
                    ]
                )

                guide(
                    title: "备份或快照损坏",
                    summary: "备份文件缺失、大小为 0，或历史快照不完整。",
                    steps: [
                        "在备份管理里删除不完整快照，保留原始备份。",
                        "先应用一次原图生成完整备份。",
                        "不要手动修改备份目录（WalletBackup）内的文件。",
                        "导入失败时确认文件未损坏，且小于 256MB。"
                    ]
                )

                guide(
                    title: "漏洞可能已被修补",
                    summary: "签名正确、权限正常，但写入探针持续失败。",
                    steps: [
                        "记录当前 iOS 版本和错误阶段。",
                        "换一台已知可用的 iOS 版本交叉验证。",
                        "不要反复写入，避免留下半套卡面。",
                        "如已修补，只能等待新的公开绕过方式。"
                    ]
                )

                guide(
                    title: "动态卡面 / 不支持",
                    summary: "Apple Card、Apple Cash 等使用动态渲染。",
                    steps: [
                        "这类卡不能替换静态卡面，应用会禁用应用按钮。",
                        "请选择普通银行卡或交通卡。",
                        "不要尝试强制写入动态卡缓存。"
                    ]
                )
            }

            Section("诊断") {
                Button {
                    UIPasteboard.general.string = diagnosticReport
                    copied = true
                } label: {
                    Label(copied ? "已复制诊断报告" : "复制诊断报告",
                          systemImage: copied ? "checkmark.circle.fill" : "doc.on.doc")
                }
            }

            Section("说明") {
                Text("修复向导只提供排查步骤，不会自动修改系统或钱包文件。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("错误修复向导")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var diagnosticReport: String {
        """
        CardFace \(AppVersion.display)
        iOS \(UIDevice.current.systemVersion)
        \(SignatureIdentity.diagnosticText)
        扫描状态: \(service.status)
        错误: \(service.errorMessage ?? "无")
        最近日志:
        \(service.recentLog(20))
        """
    }

    @ViewBuilder
    private func guide(title: String, symptom: String? = nil,
                       summary: String? = nil, steps: [String]) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                if let symptom {
                    Text("现象：\(symptom)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let summary {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(step)
                            .font(.caption)
                    }
                }
            }
            .padding(.vertical, 4)
        } label: {
            Text(title).font(.subheadline.weight(.semibold))
        }
    }
}
