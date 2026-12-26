# 腕阅 0.3.1（构建号 7）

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

- 阅读界面、双指翻页、图片缩放和表冠校准均关闭滚动指示条。
- 护眼绿和羊皮纸等主题整屏使用同一底色。TXT 和 EPUB 的每一行均以原字号绘制，圆角处调整换行，表冠与双指翻页均关闭滚动指示。
- 默认全屏阅读，正文上下边距为零，整屏文字自动分配行间剩余高度，章节末尾保留自然行距。点屏幕上方三分之一打开菜单，左边缘右滑回书架。下方区域左半屏后退，右半屏前进。全屏下隐藏应用工具栏和进度，系统时间的隐藏取决于 watchOS。关闭全屏可恢复带返回键和进度的顶栏。
- 表冠按行程翻页。在手表阅读菜单中点「转动校准」，转一段习惯的距离并保存。选择「跟随手机」可用 iPhone 设置里的每屏表冠行程。数值是系统回传的相对位移，数值越大需要转得越远。放大原图时转动表冠仍然缩放。
- 双指互点使用 watchOS 的原生滚动动作。滚动开始时切换预排页面，应用不会模拟点击。系统需要先识别手势。需要在兼容的手表上启用双指互点。
- PDF 默认裁边、按宽度分屏，页码后显示本页的分段位置。点中央可切换「显示原始整页」、跳页或「放大原图」。放大模式用表冠调节 1 至 6 倍，拖动查看细节，点图片切换 1 倍和 2 倍。遇到浅色笔迹或复杂图版，使用原始整页核对。
- 对小字扫描书，在 iPhone 书架点「生成手表文字版」。手机优先提取文字，文字层过短时用本机 Vision 识别，生成单独的 TXT 并尝试发送。原 PDF 保留。图片、分栏和公式可能丢失或识别有误。连接暂不可用时可稍后从书架重新发送。
- TXT 和 EPUB 文字支持字号、行距、段距、字距、边距和主题同步。输入文件上限 80 MiB，传输包上限 128 MiB。

## 构建与验证

仓库工作流使用 XcodeGen 从 `project.yml` 重建工程并运行 `python3 scripts/fix_embed.py`。若用此方式改标识，请同步修改 project.yml。GitHub Actions 工作流 Build WristReader (unsigned) 会编译设备版本、运行 iOS 模拟器 XCTest，导出未签名包与日志。

模拟器检查包括表冠位移、反向翻页、旧偏好兼容、触摸分区、圆角文字分页、PDF 分段和书签。仍需在配对手表上确认时钟隐藏、手势响应、表冠手感和实际传书。
参考实现及平台说明见 [HackerNewsWatch](https://github.com/wieslawsoltes/HackerNewsWatch)、[WatchOs-Pdf-Reader](https://github.com/JvAlm71/WatchOs-Pdf-Reader)、[Apple 原生双指滚动](https://developer.apple.com/documentation/swiftui/scrollinputkind/handgestureshortcut) 和 [watchOS 时钟显示的社区实践](https://medium.com/@zj56789012/how-to-hide-time-on-apple-watch-9893ed0eff09)。

本项目基于 MarjoeFinn/Awread，沿用 GPL-3.0 许可，详见 LICENSE。功能设计参考 [阅读](https://github.com/gedoor/legado)。第三方依赖 ZIPFoundation 使用 MIT 许可。
