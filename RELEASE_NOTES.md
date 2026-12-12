# CardFace Studio 1.2（Build 19）

一个在本人设备上自定义 Apple Wallet 银行卡/交通卡卡面的 iOS App。通过公开的 hotd0g 沙盒逃逸修改 Wallet 本地卡面缓存；不联网、不上传数据。

## 本次更新（Build 19）

- 快照治理：原始备份永久保留，历史快照只保留最近 3 份；增加备份总占用显示、清理入口和磁盘空间预检。
- 还原保护：还原原图/快照前先保存当前卡面，支持“撤销还原”。
- 批量安全：逐卡结果、失败自动回滚本次已成功的卡、可取消剩余任务。
- 导入安全：先写临时目录，校验文件存在且非空后再移动；不覆盖已有文件。
- 卡面状态：列表显示“原始 / 已更换 / 未备份”，详情显示最后更换时间。
- 选图与预览：相册 + 文件 App；按每张卡实际比例裁剪；应用前可查看最终输出效果。
- 体验：应用前检查清单、下拉刷新、扫描阶段提示。
- 修复“查看最终效果”首次打开空白：改为把渲染图作为 sheet 数据传入。
- 备份目录写入卡名元数据，备份列表优先显示卡名，不再优先显示内部 ID。
- 批量应用改为逐卡选图：勾选几张卡，就为每张卡分别选择图片（相册或文件 App）。
- 修复“未知卡片”备份：扫描现在返回 Wallet 中所有卡（主列表只展示可更换的卡），备份用 SafeToken 与全部卡 ID 自动匹配，不再依赖主列表或手动猜卡片。
- 保留“选择对应卡片还原”作为卡 ID 确实变化时的兜底。
- “选择对应卡片还原”增加二次确认，显示备份名、快照、目标卡名和覆盖提示，减少误触。
- 主页面不再显示“原始/已更换”，只显示“有备份/无备份”，减少误导。
- 主页面增加搜索和“全部/银行卡/交通卡”筛选。
- 备份管理增加卡面缩略图和按卡名搜索。
- 移除所有“原始卡面/已更换”状态展示，只保留“有备份/无备份”。
- 备份管理内所有还原操作（原图、快照、关联卡片、全部还原）都增加二次确认。
- 二次确认改为居中系统 Alert，修复确认框出现在页面顶部/浮层位置不对的问题。
- 打开备份管理时如果卡片列表为空，会自动重新扫描；右上角菜单也可手动“重新扫描卡片”。
- 保留 Build 9 的签名自检修正：匹配的 Ad Hoc 只显示橙色提醒，Bundle ID/App ID 不匹配才红色拦截。

## 发布资产

- `CardFace-1.2-build19-unsigned.ipa`：**未签名 IPA**
- `CardFace-1.2-build19-unsigned.ipa.sha256`：SHA-256 校验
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
