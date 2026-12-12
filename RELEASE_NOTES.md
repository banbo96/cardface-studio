# CardFace Studio 1.2.6（Build 9）

一个在本人设备上自定义 Apple Wallet 银行卡/交通卡卡面的 iOS App。通过公开的 hotd0g 沙盒逃逸修改 Wallet 本地卡面缓存；不联网、不上传数据。

## 本次修正（Build 9）

- 版本号调整为 **1.2.6（Build 9）**。
- 公开工程默认 Bundle ID 为 `com.cardface.studio`（与分享包一致），无需再手动改默认值。
- 修正签名自检：**Bundle ID 与 App ID 匹配的 Ad Hoc 签名不再被红色拦截**，改为橙色提醒并允许直接扫描。
- 红色拦截只保留给真正的致命问题：Bundle ID 与 App ID 不匹配。
- 更新错误提示与“关于”页文案，明确 Ad Hoc 在 App ID 匹配时可尝试，Apple Development 更稳。
- 已实测：iPhone 18 Pro / iOS 27.2.1，匹配的 Ad Hoc 签名（`get-task-allow=false`）扫描 9 张卡耗时 0.1s。

## 发布资产

- `CardFace-1.2.6-build9-unsigned.ipa`：**未签名 IPA**
- `CardFace-1.2.6-build9-unsigned.ipa.sha256`：SHA-256 校验
- `simulator-smoke.png`：CI 模拟器启动冒烟截图

> **重要：未签名 IPA 不能直接安装运行。** GitHub Actions Runner 没有你的证书/profile。请使用你自己的 Apple ID 重签后再安装；不要把签名 IPA/描述文件公开。
>
> **默认 Bundle ID 为 `com.cardface.studio`，工程默认值不要改。** 只有签名 profile 的 App ID 与该默认值不一致时，才在签名前用 `./scripts/set-bundle-id.sh <ipa> <profile-bundle-id>` 临时对齐一份 IPA 副本。

## 功能

- 自动发现 Wallet 银行卡/交通卡，预览当前卡面；
- 相册选图、按卡面比例裁剪、应用；
- 首次备份原图，之后每次应用保存历史快照；
- 还原原始卡面或任意快照，支持还原全部；
- 备份管理：查看大小/时间、导出/导入 `.cardfacebackup`、删除；
- 批量应用：多选卡，一张图一次写入；
- 尺寸自适应：按卡面现有 `@2x`/`@3x` 尺寸输出；
- 签名自检：App ID 不匹配红色提示；匹配的 Ad Hoc 橙色提醒但可扫描。

## 要求

- iPhone，已在 **iPhone 18 Pro / iOS 27.2.1** 上实测；
- 匹配的签名身份：自己的 Apple ID 开发签名，或 App ID 匹配的 Ad Hoc profile；
- **硬性要求：profile App ID 与 bundle ID 匹配（或 wildcard）**；
- 推荐 Apple Development（`get-task-allow=true`）；匹配的 Ad Hoc 已实测可用，失败再换开发签名；
- **没有开发者后台权限、只有购买的固定 Ad Hoc 证书/profile**：无法保留原 Bundle ID；需让卖家换 wildcard/匹配 profile，或改用开发签名，或改一份 IPA 副本的 Bundle ID（详见 `SIGNING.md`）；
- 独立安装，不要用 LiveContainer；
- 免费账号限制：每台设备 3 个 App、7 天有效。

## CI

- `macos-latest`
- 最新稳定 Xcode（`latest-stable`）
- 最新 XcodeGen（Homebrew）
- 构建 iPhoneOS 未签名 App、打包 IPA
- 模拟器安装/启动/截图冒烟
- tag `v*` 自动创建 Release

## 风险

本项目使用未修补的 iOS 0-day，仅限本人设备、本人卡片、个性化用途。Apple 可能在后续系统修复；卡面修改不改变 Secure Element 余额/支付凭证，但异常时可能需要重新添加卡片。请先备份，风险自负，不提供担保。

## 许可

- hotd0g：Simon Münch（lostfnm），GPL-3.0
- 裁剪组件参考 AirCard-iOS（Mak5er），MIT
- 本项目按 GPL-3.0 分发，作者 banbo
