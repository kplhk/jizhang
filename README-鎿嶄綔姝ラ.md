# 记账 IPA（Windows + GitHub 云编译）

## 包里有什么
- `JiZhang/`：SwiftUI 源码（手动记账、分类、日期、商户、备注、支付方式、按月结余、右滑删除、灰色背景图+玻璃卡片，数据存在手机本地，离线可用）
- `project.yml`：XcodeGen 工程配置（云端自动生成 Xcode 工程）
- `.github/workflows/build-ipa.yml`：GitHub Actions 云编译配置，自动产出未签名 IPA

注意：照片自动识别分类需要联网 AI，离线原生版没有这个功能；其余记账功能都在。

## Windows 操作步骤
1. 注册 GitHub 账号，新建一个仓库（Repository），名字随便，比如 `jizhang`。
2. 把本压缩包解压，在仓库页面点 `Add file → Upload files`，把解压出的全部文件和文件夹拖进去上传（包括隐藏的 `.github` 文件夹；如果网页拖拽漏掉它，单独在仓库里新建文件 `.github/workflows/build-ipa.yml`，把包里同名文件内容粘贴进去）。
3. 上传后点仓库上方 `Actions`，能看到 `Build unsigned IPA` 正在运行；没有运行就点它再点 `Run workflow`。
4. 等几分钟变绿，点进这次运行，底部 `Artifacts` 里下载 `JiZhang-unsigned-ipa`，解压得到 `JiZhang-unsigned.ipa`。
5. Windows 上安装 AltServer（官网 altstore.io 下载 Windows 版），同时装好 iTunes 和 iCloud（官网版，不要微软商店版）。
6. iPhone 和电脑连同一个 Wi-Fi，数据线连一次电脑，在 AltServer 图标菜单里选 Install AltStore，用你的 Apple ID 登录，把 AltStore 装进手机。
7. 在手机 AltStore 的 My Apps 里点左上角 `+`，选择下载好的 `JiZhang-unsigned.ipa`，签名安装。
8. 免费 Apple ID 签名 7 天过期，AltStore 在同一 Wi-Fi 下会自动续签；付费开发者账号 1 年。

## 改名字/图标
- App 显示名在 `project.yml` 的 `CFBundleDisplayName` 改。
- 包名 `com.danni.jizhang` 如与别人冲突，在 `project.yml` 两处一起改。
