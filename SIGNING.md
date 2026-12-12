# 签名要求 / Signing Requirements

[中文](#中文) · [English](#english)

---

<a id="中文"></a>
## 中文

CardFace 必须以独立 App 安装，并且签名身份与 Bundle ID 匹配。

### 硬性要求

provisioning profile 的 **App ID 必须与 IPA 的 Bundle ID 一致**，或使用 wildcard App ID。运行时的 `application-identifier` 通常是 `TEAM.bundleID`；如果 Bundle ID 与 App ID 不一致，`siriactionsd` 会拒绝 bookmark 请求，扫描失败。

### 推荐：Apple Development

- 使用自己的 Apple ID + Apple Development profile。
- `get-task-allow=true` 最稳定。
- profile 的 App ID 必须与 App 的 Bundle ID 匹配，或使用 wildcard App ID。
- **不要**在 LiveContainer 中运行。
- 免费 Apple ID：每台设备最多 3 个 App，profile 7 天有效。
- 不要提交或公开签名 IPA、provisioning profile、设备 UDID。

### Ad Hoc / Distribution

Ad Hoc 不是一律被拒绝。已在 iPhone 18 Pro / iOS 27.2.1 实测：把 IPA 的 Bundle ID 改成 Ad Hoc profile 的 App ID 后，即使 `get-task-allow=false`，也能扫描 9 张卡 / 0.1s。

- App ID 匹配时，可以先试 Ad Hoc。
- 如果扫描报连接/权限错误，改用 Apple Development。
- Distribution/企业 profile 未测试；同样遵循 App ID 匹配规则。

### 只有购买来的固定 Ad Hoc 证书

`.p12` 证书本身**不含 App ID**；`.mobileprovision` profile 里才有，且由 Apple 签名，不能手改。没有卖家开发者账号的后台权限，就无法为不同的 Bundle ID 生成新 profile。

如果卖家的 profile 使用**显式 App ID**（例如 `TEAM.com.vendor.app`），且你没有后台权限：

- **不能**保留 App 原 Bundle ID 继续用这个 profile；运行时 `application-identifier` 与 App 身份不一致，`siriactionsd` 会拒绝扫描。
- 现实选项：
  1. **让卖家重新签发 profile**：wildcard（`TEAM.*`）或 App ID 与你 Bundle ID 匹配的 profile。同一张 Distribution 证书可以复用；必须包含你的设备 UDID。
  2. **用自己的 Apple ID 做 Apple Development 签名**（Xcode / SideStore / AltStore / Sideloadly）。Bundle ID 不变。免费账号 7 天 / 3 App；付费 Apple Developer Program 1 年 / 100 台，并且有自己的后台，可创建 wildcard Ad Hoc profile。
  3. **改一份临时 IPA 副本的 Bundle ID** 去适配 profile（本项目文档里的 workaround）。
  4. **换支持 wildcard/自定义 Bundle ID 的签名服务**；先评估证书吊销、隐私、服务稳定性风险。
- 不要伪造 `application-identifier` entitlement：profile 不授权，运行时仍会失败。
- Ad Hoc 只是分发方式，不是漏洞的硬性要求；匹配的 Apple Development 也可以。

CardFace 不使用 Push Notifications、Associated Domains 等会阻止 wildcard profile 使用的 capability。

### 默认 Bundle ID

项目默认是 `com.cardface.studio`。**不要**为了匹配 profile 去改工程的 `PRODUCT_BUNDLE_IDENTIFIER`。如果 profile 的 App ID 不一致，改一份 **IPA 副本**（或签名时传临时 Bundle ID），不要改工程默认值。

### 如果签名 profile 使用不同的 App ID

很多签名工具使用已有的 profile/App ID（例如 `TEAM.some.app`），与 IPA 默认的 `com.cardface.studio` 不一致。签名前必须把 IPA 的 `CFBundleIdentifier` 改成 profile 的 Bundle ID。

```bash
./scripts/set-bundle-id.sh CardFace-1.2.6-build9-unsigned.ipa com.yourteam.cardface
```

然后用匹配的 profile 签名。Wildcard App ID 也可以；最终生成的 `application-identifier` 必须与最终 Bundle ID 匹配。

---

<a id="english"></a>
## English

CardFace must be installed as a standalone app whose signing identity matches its bundle ID.

### Hard requirement

The provisioning profile's **App ID must match the IPA's bundle ID** (or be a wildcard App ID). The runtime entitlement `application-identifier` is normally `TEAM.bundleID`; if the bundle ID and App ID disagree, `siriactionsd` rejects the bookmark request and scanning fails.

### Recommended: Apple Development

- Use your own Apple ID with an Apple Development profile.
- `get-task-allow=true` is the most reliable setup.
- The profile's App ID must match the app's bundle ID, or use a wildcard App ID.
- Do **not** run it inside LiveContainer.
- Free Apple IDs are limited to 3 apps per device and 7-day profiles.
- Do not commit or publish signed IPAs, provisioning profiles, or device UDIDs.

### Ad Hoc / Distribution profiles

Ad Hoc is **not categorically rejected**. Tested on an iPhone 18 Pro running iOS 27.2.1: after changing the IPA's bundle ID to match the Ad Hoc profile's App ID, the app scanned 9 cards in 0.1s even though `get-task-allow=false`.

- If the App ID matches, try the Ad Hoc build first.
- If the scan fails with a connection/permission error, switch to Apple Development.
- Distribution/enterprise profiles are untested; the same App ID rule applies.

### If you only have a purchased/fixed Ad Hoc certificate

A `.p12` certificate does **not** contain an App ID. The `.mobileprovision` profile does, and Apple signs that profile; you cannot edit it. Without access to the seller's Apple Developer account, you cannot generate a new profile for a different bundle ID.

If the seller's profile uses an **explicit App ID** (for example `TEAM.com.vendor.app`) and you have no portal access:

- You **cannot** keep the app's original bundle ID and use that profile. The runtime `application-identifier` will disagree with the app identity, and `siriactionsd` will reject the scan.
- Your realistic options are:
  1. **Ask the seller to reissue the profile** as a wildcard (`TEAM.*`) or with an App ID that matches your bundle ID. The same Distribution certificate can be reused; your device UDID must be included.
  2. **Use your own Apple ID with Apple Development signing** (Xcode, SideStore, AltStore, or Sideloadly). The bundle ID stays unchanged. Free accounts: 7 days / 3 apps. Paid Apple Developer Program: 1 year / 100 devices, and you get your own portal where you can create a wildcard Ad Hoc profile.
  3. **Change a temporary IPA copy's bundle ID** to the profile's App ID (the workaround this project documents).
  4. **Use another signing service** that supports wildcard or custom bundle IDs. Evaluate certificate-revocation, privacy, and service-continuity risks first.
- Do **not** fake the `application-identifier` entitlement: the profile does not authorize it, and runtime checks will still fail.
- Ad Hoc is a distribution method, not a requirement of the exploit. Matching Apple Development signing works too.

CardFace does not use Push Notifications, Associated Domains, or other capabilities that would prevent a wildcard profile from being used.

### Default bundle ID

The project default is `com.cardface.studio`. Do not edit the project's `PRODUCT_BUNDLE_IDENTIFIER` just to match a profile. If your signing profile's App ID differs, change a **copy of the IPA** (or pass a temporary bundle ID at signing time), not the project default.

### If your signing profile uses a different App ID

Many signing tools use an existing profile/App ID (for example `TEAM.some.app`) that does not match the IPA's default `com.cardface.studio`. The IPA's `CFBundleIdentifier` must be changed to the profile's bundle ID before signing.

```bash
./scripts/set-bundle-id.sh CardFace-1.2.6-build9-unsigned.ipa com.yourteam.cardface
```

Then sign the resulting IPA with the matching profile. A wildcard App ID also works; the generated `application-identifier` must match the final bundle ID.
