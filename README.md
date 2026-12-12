# CardFace Studio（卡面工坊）

A personal iOS app for customizing Apple Wallet card artwork on **your own device and your own cards**.

> **Research / exploit project — not an App Store app.**
> This project uses the public hotd0g sandbox escape (an unpatched iOS 0-day at the time of writing) to modify Wallet's local card-art cache. It is not affiliated with Apple. Use only on devices and cards you own; back up your card art; use at your own risk. Do not use it for fraud, unauthorized access, or bypassing payment controls.

Author: **banbo** · Version **1.2 (Build 32)** · Tested on **iPhone 18 Pro, iOS 27.2.1**.

---

## 中文说明

**卡面工坊**是一个在本人 iPhone 上自定义 Apple Wallet 银行卡/交通卡卡面的 App。它通过公开的 hotd0g 沙盒逃逸修改 Wallet 的本地卡面缓存；全程本地运行，不联网、不上传数据。

**主要功能**

- 自动发现 Wallet 中的银行卡/交通卡，并显示当前卡面；
- 从相册选图，按卡面比例裁剪（1536×969）后应用；
- 首次应用自动备份原图，之后每次应用保存带时间戳的历史快照；
- 可还原原始卡面或任意快照，也可一键还原全部原始卡面；
- 备份管理：查看备份大小/时间，导出/导入 `.cardfacebackup`，删除备份或快照；
- 批量应用：多选卡片，用同一张图一次写入；
- 尺寸自适应：读取每张卡现有 `@2x`/`@3x` 卡面的实际尺寸，按原尺寸输出；
- 显示当前卡面状态：原始 / 已更换 / 未备份，并显示最后更换时间；
- 历史快照只保留最近 3 份，支持备份总占用显示、清理和磁盘空间预检；
- 还原原图/快照前自动保存当前卡面，支持撤销还原；
- 批量应用失败自动回滚本次已成功的卡，逐卡显示结果，可取消剩余任务；
- 相册 + 文件 App 选图，按每张卡实际比例裁剪，可预览最终输出效果；
- 启动签名自检：Bundle ID 与 App ID 不匹配时红色提示；已匹配的 Ad Hoc 签名显示橙色提醒，仍可直接扫描。

**环境与签名**

- iPhone 18 Pro、iOS 27.2.1 已实测；其他 iOS 版本请自行验证。
- macOS + Xcode 26.3+ + XcodeGen。
- 必须使用与 App 的 Bundle ID **匹配的签名身份**（自己的 Apple ID 开发签名，或 App ID 匹配的 Ad Hoc profile）：
  - **硬性要求：profile 的 App ID 必须与 App 的 bundle ID 一致，或使用 wildcard。** 不匹配时 `application-identifier` 对不上，扫描会失败。
  - 推荐 **Apple Development** 开发签名（`get-task-allow=true`），最稳定。
  - **已实测：匹配的 Ad Hoc 签名（`get-task-allow=false`）在 iOS 27.2.1 上也能扫描**；如果 Ad Hoc 失败，再改用 Apple Development。
  - 独立安装，**不要用 LiveContainer**。
- 免费 Apple ID 限制：每台设备最多 3 个 App，7 天有效。
- **没有开发者后台权限、只有购买来的固定 Ad Hoc 证书/profile？** 证书本身不含 App ID，profile 里的 App ID 决定能签哪个 Bundle ID，且不能手改。固定 profile 无法保留原 Bundle ID；可选：让卖家换 wildcard 或匹配你 Bundle ID 的 profile；或用自己的 Apple ID 开发签名（Bundle ID 不变，免费 7 天/3 App）；或改一份 IPA 副本的 Bundle ID 去适配。详见 [SIGNING.md](SIGNING.md)。
- **默认 Bundle ID 为 `com.cardface.studio`，不需要为了签名去改工程。** 只有签名 profile 的 App ID 与 IPA 的 bundle ID 不一致时，才需要在签名前临时改一份 IPA：

  ```bash
  ./scripts/set-bundle-id.sh CardFace-1.2-build32-unsigned.ipa <profile 的 bundle ID>
  ```

  然后再签名安装；否则会出现 `application-identifier` 不匹配。`project.yml` 里的默认值不要改。

**构建**

```bash
xcodegen generate

xcodebuild \
  -project CardFace.xcodeproj \
  -scheme CardFace \
  -sdk iphoneos \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build \
  DEVELOPMENT_TEAM=<你的TeamID> \
  -allowProvisioningUpdates build
```

默认 bundle ID 是 `com.cardface.studio`；本地签名时让 Xcode 为它创建匹配的 App ID，或使用 wildcard。只有签名环境要求已有 App ID 时才改。

**使用步骤**

1. 打开 App，阅读并接受风险提示；
2. 等待扫描（iOS 27.2.1 通常少于 1 秒；快速路径回退时可能 10–20 秒）；
3. 选择银行卡/交通卡 → 选择图片 → 裁剪 → 应用；
4. 从多任务强制退出 Wallet，再重新打开查看新卡面；
5. 需要恢复时，在卡片详情或“备份管理”里还原原始卡面/历史快照。

**卸载与卡面保留**

- CardFace 修改的是 Apple Wallet 的本地卡面缓存（`Library/Passes/Cards/...`），不在 App 沙盒内。
- 卸载 CardFace 不会立即还原卡面；没有 App 设置的过期时间。
- 但这不是永久保证：重新添加卡片、Wallet 重新下载卡片资料、iOS 更新/恢复、换机、退出 iCloud、缓存重建等都可能恢复官方卡面。
- 卸载 App 会删除 App 沙盒内的原始备份和历史快照，之后无法在 App 内一键还原。
- 建议卸载前先“还原原卡面”，或在“备份管理”导出 `.cardfacebackup` 到“文件”；需要时重装后导入。
- 卡面修改只影响本地显示，不改变 Secure Element 余额或支付凭证。

**风险与合规**

- 底层使用未修补的 iOS 0-day；Apple 可能在后续系统更新中修复。
- 仅限本人设备、本人卡片、个性化用途；不要用于欺诈、未授权访问或绕过支付控制。
- 卡面修改不改变 Secure Element 中的余额或支付凭证，但异常时可能需要重新添加卡片；应用前会自动备份原图。
- 可能违反 Apple、银行或交通卡服务条款；风险自负，不提供任何担保。
- 仓库不包含签名 IPA、provisioning profile、设备 UDID 或卡面备份。

**许可与致谢**

- hotd0g：Simon Münch（lostfnm），GPL-3.0；
- 裁剪组件参考 AirCard-iOS（Mak5er），MIT；
- 本项目按 GPL-3.0 分发，作者 **banbo**。

---

## Features

- Automatically discover payment cards and transit cards in Wallet.
- Preview the current card art.
- Pick a photo, crop it to the card aspect ratio (1536×969), and apply it.
- Back up the original art before the first write; preserve it across repeated applies.
- Versioned snapshots: every subsequent apply saves the current art to a timestamped snapshot before writing.
- Restore the original or any snapshot; restore all originals.
- Backup manager: list, export/import a `.cardfacebackup` archive, delete backups/snapshots.
- Batch apply: select multiple cards and apply one image to all of them.
- Size adaptation: read the card's existing `@2x`/`@3x` sizes and render at those dimensions.
- Signature preflight: red only when the App ID does not match the bundle ID; a matching Ad Hoc signature gets an orange notice and can still scan.
- No network access; backups stay in the app sandbox.

---

## Requirements

- macOS with Xcode 26.3+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- An iPhone with developer mode enabled
- A signing identity whose profile App ID matches the app's bundle ID: your own **Apple Development** identity, or a matching **Ad Hoc** profile
- A free account works, but is limited to 3 apps per device and 7-day profiles

See [SIGNING.md](SIGNING.md) for the signing rules. In short:

- **Hard requirement: the profile's App ID must match the app's bundle ID (or use a wildcard App ID).** A mismatch makes `application-identifier` disagree and the scan fails.
- **Apple Development is recommended** (`get-task-allow=true`).
- **Tested: a matching Ad Hoc profile (`get-task-allow=false`) also scanned successfully on iOS 27.2.1.** If Ad Hoc fails for you, switch to Apple Development.
- Install standalone; do **not** use LiveContainer.
- **The default bundle ID is `com.cardface.studio`; do not edit it just to match a profile.** Only if your profile's App ID differs, make a temporary copy of the IPA and align its bundle ID:
  `./scripts/set-bundle-id.sh <ipa> <profile-bundle-id>` before signing.
- **Only have a purchased, fixed Ad Hoc certificate/profile and no developer-portal access?** A certificate does not contain an App ID; the profile does, and it cannot be edited. A fixed profile cannot keep the app's original bundle ID. Ask the seller for a wildcard or matching-App-ID profile, use your own Apple ID development signing (bundle ID unchanged; free = 7 days/3 apps), or change a temporary IPA copy's bundle ID. See [SIGNING.md](SIGNING.md).

---

## Build

```bash
xcodegen generate

xcodebuild \
  -project CardFace.xcodeproj \
  -scheme CardFace \
  -sdk iphoneos \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build \
  DEVELOPMENT_TEAM=<YOUR_TEAM_ID> \
  -allowProvisioningUpdates build
```

Then install `build/Build/Products/Release-iphoneos/CardFace.app` to your device with Xcode or `devicectl`.

The default bundle identifier is `com.cardface.studio`. For local signing, let Xcode create a matching App ID for it, or use a wildcard App ID; only change the bundle ID if your signing setup requires an existing App ID.

---

## Usage

1. Open the app, read the risk notice, and accept.
2. Wait for the scan (usually <1s on iOS 27.2.1; can take 10–20s if the fast path falls back).
3. Select a card, choose an image, crop, and apply.
4. Force-quit Wallet from the app switcher, then reopen it to see the new artwork.
5. To revert: open the card or Backup Manager and restore the original/snapshot.

The first apply stores the original artwork. Later applies create snapshots. Test on a low-risk card and restore it afterward.

## Uninstall and card-art retention

- CardFace modifies Wallet's local card-art cache (`Library/Passes/Cards/...`), which lives outside the app sandbox.
- Uninstalling CardFace does **not** immediately revert the artwork; there is no app-imposed expiry.
- It is **not permanent**: re-adding the card, Wallet re-downloading card data, an iOS update/restore, changing devices, signing out of iCloud, or rebuilding caches may restore the official artwork.
- Uninstalling the app **deletes its original backups and snapshots**, so you cannot restore from inside the app afterward.
- Before uninstalling, restore the original artwork, or export `.cardfacebackup` from Backup Manager to Files and import it after reinstalling.
- Card-art changes affect local display only; they do not change Secure Element balances or payment credentials.

---

## Repository layout

```text
CardFace/
  CardFaceApp.swift
  ContentView.swift
  WalletService.swift
  Models.swift
  ImageEngine.swift
  SignatureIdentity.swift
  BackupManagerView.swift
  BatchApplyView.swift
  CardPhotoCropView.swift
  WalletBridge.h/.m          # hotd0g-derived sandbox-escape bridge
  Assets.xcassets/
scripts/set-bundle-id.sh     # align an unsigned IPA with your profile App ID
project.yml                  # XcodeGen project definition
SIGNING.md
LICENSE                      # GPL-3.0 (hotd0g)
LICENSE-AirCard-MIT          # MIT (crop component)
THIRD_PARTY_NOTICES.md
```

The repository does **not** contain signed IPAs, provisioning profiles, device UDIDs, or card backups.

---

## How it works (brief)

- The hotd0g bridge obtains a sandbox extension for `/var/mobile/Library/Passes/Cards` via `siriactionsd` and the LocalStorage FileProvider `fid=<inode>` path.
- Payment/transit card art is stored in `<cardID>.pkpass/` as `cardBackgroundCombined@2x.png`, `@3x.png`, `cardBackgroundCombined.pdf`, etc.
- These local art files are not listed in the signed `manifest.json`; replacing them and invalidating `<cardID>.cache` makes Wallet re-render the card.
- The app backs up the current art before writing and verifies/rolls back on failure.

---

## Security, privacy, and legal

- The underlying exploit is unpatched at the time of writing and may be fixed in a future iOS release.
- The app does not contain network code and does not upload data.
- Card art changes do not change Secure Element credentials or balances, but an unsupported modification can require re-adding a card. Keep backups.
- Use only on your own devices and cards. You are responsible for complying with Apple, bank, and transit-card terms.
- No warranty; use at your own risk.

---

## Credits and license

- **hotd0g** by Simon Münch (lostfnm), GPL-3.0: <https://github.com/lostfnm/hotd0g>
- Crop component adapted from **AirCard-iOS** (Mak5er), MIT: <https://github.com/Mak5er/AirCard-iOS>
- CardFace Studio by **banbo**, distributed under GPL-3.0 because it includes the hotd0g-derived bridge.
