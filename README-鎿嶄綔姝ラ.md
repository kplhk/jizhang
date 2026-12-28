# 记账 IPA 新版操作步骤（Windows）

## 这次更新了什么
主页只记账 + 左上角设置抽屉、数字日期日历选日、年度账单、分类统计、
一键记账（付款截图离线识别）、快捷指令操作、拍照记账、换背景照片、
按钮换色、月预算、删除撤销、金额隐藏、灵动岛实时活动。

## 上传覆盖（仓库 kplhk/jizhang）
解压压缩包，把里面**所有内容**拖进仓库覆盖（Add file → Upload files），
包括新增的 `JiZhangWidget` 文件夹和 `JiZhang/JiZhangAttributes.swift`。
`.github` 文件夹如果拖不上去，单独打开仓库里的 `.github/workflows/build-ipa.yml`
确认 `runs-on: macos-26-intel`（这一行之前已经改过就不用动）。
提交后 Actions 自动编译，约 12–15 分钟（大头是装 XcodeGen）。

## 下载与签名安装
1. Actions 里点最新一次运行，底部 Artifacts 下载 `JiZhang-unsigned-ipa`，解压得到 IPA。
2. Windows 打开 AltServer（需官网版 iTunes + iCloud），iPhone 与电脑同一 Wi-Fi，
   先用数据线连一次，AltServer 菜单 Install AltStore，用你的 Apple ID 装到手机。
3. 手机打开 AltStore → My Apps → 左上角「+」选 IPA，签名安装（覆盖旧版，账单数据保留）。
4. 免费 Apple ID 签名 7 天过期，AltStore 在同一 Wi-Fi 下会自动续签；
   过期打不开时连上电脑在 AltStore 里点 Refresh。

## 快捷指令一键记账设置
1. 打开「快捷指令」App，新建快捷指令。
2. 添加操作「截取屏幕快照」。
3. 添加操作「一键记账」（记账 App 提供），把屏幕快照传给它。
4. 命名「一键记账」保存。
5. 绑定触发：设置 → 辅助功能 → 触控 → 轻点背面 → 轻点两下 → 选这个快捷指令
   （或绑操作按钮 / 锁屏控件）。
以后付完款敲两下背面，自动截图识别入账，灵动岛显示结果。

## 说明
- 识别用手机本地 Vision 文字识别，离线完成，不联网；识别不清会让你核对。
- 数据保存在手机本地（UserDefaults），覆盖安装不丢；卸载 App 会删数据。
- 灵动岛需要在 iPhone 设置里允许「记账」的实时活动。
