# 腕阅 0.2.0（构建号 3）

iPhone 导入 TXT、EPUB 和 PDF，通过 WatchConnectivity 传到 Apple Watch 后可离线阅读。系统最低版本为 iOS 18 和 watchOS 11。此包提供 Xcode 工程及源码，需要重新编译并签名。请保留已安装的旧应用和书籍原件，先尝试覆盖更新。

## 给负责签名的开发者

1. 在装有 iOS 和 watchOS SDK 的 Mac 上打开包内的 `WristReader.xcodeproj`。首次打开需让 Swift Package Manager 下载 ZIPFoundation 0.9.20。工程已生成，可直接用 Xcode。
2. 选择手机和手表两个 target，沿用上一次安装时的 Team 和实际签名使用的两个 Bundle ID，确认两端签名配置均覆盖相应设备。若上次重签改过标识，请同时更新下表三项。
3. 选择 `WristReader` scheme 和通用 iOS 设备，执行 Product → Archive，在 Organizer 用原有分发方式导出。手表程序应位于 `WristReader.app/Watch/WristReaderWatch.app`。若沿用独立签名工具，可在项目目录运行 `bash build.command` 生成新的 `WristReader-unsigned.ipa`，再由签名工具依次签好内层手表应用和外层手机应用。只给旧包重签不会更新阅读器代码。

| 配置 | 工程默认值 |
| --- | --- |
| iOS Bundle ID | `com.marjoe.wristreader` |
| watchOS Bundle ID | `com.marjoe.wristreader.watchkitapp` |
| 手表端 WKCompanionAppBundleIdentifier | `com.marjoe.wristreader` |

## 阅读操作

- 点左上角箭头、从屏幕左边缘向右滑，或点中央后选「返回书架」。点书架的「继续阅读」回到上次位置。
- 点左右两侧、横滑或转动表冠翻页。默认表冠一次连续转动最多翻一屏，停转后重新计数。在 iPhone 设置或手表阅读菜单调整表冠速度，慢、中、快连续翻屏的最短间隔为 0.8、0.45、0.25 秒。手表可选择跟随手机，也可单独设置。图片放大时不限制连续缩放。启用系统双指互点和手机端的翻页开关后，食指与拇指互点两下前进一屏。应用在后台预排后两屏和前一屏，缓存最多六个页面。切换书籍和退出时保存进度。
- 点中央打开目录，开启「沉浸阅读」可隐藏应用工具栏。为系统时间和表盘圆角留出空间。再点中央可恢复工具栏。
- PDF 默认裁边、按宽度分屏，页码后显示本页的分段位置。点中央可切换「显示原始整页」、跳页或「放大原图」。放大模式用表冠调节 1 至 6 倍，拖动查看细节，点图片切换 1 倍和 2 倍。遇到浅色笔迹或复杂图版，使用原始整页核对。
- 对小字扫描书，在 iPhone 书架点「生成手表文字版」。手机优先提取文字，文字层过短时用本机 Vision 识别，生成单独的 TXT 并尝试发送。原 PDF 保留。图片、分栏和公式可能丢失或识别有误。连接暂不可用时可稍后从书架重新发送。
- TXT 和 EPUB 文字支持字号、行距、段距、字距、边距和主题同步。输入文件上限 80 MiB，传输包上限 128 MiB。

## 构建与验证

仓库工作流使用 XcodeGen 从 `project.yml` 重建工程并运行 `python3 scripts/fix_embed.py`。若用此方式改标识，请同步修改 project.yml。GitHub Actions 工作流 Build WristReader (unsigned) 会编译设备版本、运行 iOS 模拟器 XCTest，导出未签名包与日志。

本次交付已做 Swift 语法树检查、工程文件与目标成员检查、PDF 分屏模拟、旧包目录和可执行权限回归检查。当前环境没有 Xcode，尚未运行此次修改的原生编译、XCTest 或真机验收。Xcode 中使用 WristReader scheme 执行 Product → Test。还需用真机确认连续双指翻页、跨章节续读、沉浸模式返回、原图放大和手机传书。

本项目基于 MarjoeFinn/Awread，沿用 GPL-3.0 许可，详见 LICENSE。功能设计参考 [阅读](https://github.com/gedoor/legado)。第三方依赖 ZIPFoundation 使用 MIT 许可。
