# 腕阅 0.4.0（构建号 11）

iPhone 导入 TXT、EPUB 和 PDF，通过 WatchConnectivity 传到 Apple Watch 后可离线阅读。系统最低版本为 iOS 18 和 watchOS 11。此包提供 Xcode 工程及源码，需要重新编译并签名。请保留已安装的旧应用和书籍原件，先尝试覆盖更新。

## 0.4.0 使用说明

- 选择「纵向滚动」，用手指拖动正文，松手后可惯性滑行。跨文字页和短章节时保留拖动距离，PDF 滚动切片去掉翻页重叠。
- 手机和手表书架都可以新建文件夹，进入后继续新建即可分层。左滑书籍可移动，左滑文件夹可改名或移除。移除分类时，书和下级文件夹移到上一级。两端通过 WatchConnectivity 交换分类记录，移动已同步的书无需重发正文。
- iPhone 先进入目标分类，再选「导入整个文件夹」或「导入书籍或压缩包」。目录和包名作为分类保留，逐本导入 TXT、EPUB 和 PDF，自动加入手表传输队列。未发送的书可单独重发。
- 支持 ZIP、RAR、7z 和 TAR 系列。建议使用无密码、单卷压缩文件。忽略链接、隐藏目录和不安全路径。多层目录最多 64 级，包内再嵌套压缩包最多 3 层。每批最多检查 2 万项，压缩包提取累计上限 1 GiB。目录结构与受支持的书籍将被保留，其他文件不会加入书架。
- iOS 解压组件与第三方许可见 Phone/ArchiveNotices.txt。

## 给负责签名的开发者

1. 在装有 iOS 和 watchOS SDK 的 Mac 上打开包内的 `WristReader.xcodeproj`。首次打开需让 Swift Package Manager 下载 ZIPFoundation 0.9.20 和 libarchive-for-swift 1.0.0。工程已生成，可直接用 Xcode。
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
- 手表书架的「全局设置」和读书菜单均可转动表冠校准每屏行程。iPhone 设置中点「每屏表冠行程」可输入精确数值，例如 1809.43。最小为 0.25，行程使用系统返回的相对位移。手表与手机按各项最近的修改同步，所有书共用。
- 「触屏翻页」可在手机设置、手表全局设置或阅读菜单切换。默认无动画。纵向滚动可停在两页之间，仿真卷页、覆盖和左右滑动支持跟手预览与回拖。轻点左右区域翻页，贴左边缘向右滑仍返回书架。表冠和捏合直接切页。翻页模式分类参考 [libreadview](https://github.com/Peyilo/libreadview)，腕阅使用 SwiftUI Canvas 绘制相邻页面。
- 「捏合翻页」默认互点两下，可关闭。单次模式依赖 Apple Watch 辅助触控。选择「互点一下」，在手表设置 → 无障碍 → 辅助触控 → 手势，将互点一下分配为轻点，激活后把焦点停在「下一屏」。这项系统映射在其他 App 也会生效。恢复互点两下时关闭辅助触控并切回对应模式。参见 [Apple 辅助触控说明](https://support.apple.com/zh-cn/111111)。
- 阅读菜单和放大原图共用一层界面。关闭后再恢复捏合和表冠输入。
- TXT、EPUB 默认取消首行缩进并清理空行。也可选择保留原文缩进、缩进一字或两字。合并中文断行只连接两端为汉字且下一行未缩进的相邻行。诗歌、代码可切换保留原文及保留换行。简体、繁体转换使用系统离线转换，原书与书签沿用原文位置。PDF 和插图不参与文字重排或转换。
- 双指互点采用原生向前滚动，首段位移直接翻页。透明的滚动视图可连续接收手势，无需按下按钮或每页重建。菜单、放大、非活动状态及末页暂停手势翻页。
- iPhone「设置 → 阅读背景 → 自定义背景图片」支持相册和文件。拖动取景，双指或滑杆缩放，按手表比例裁切。透明度 0% 表示图片完全显示，100% 表示只显示原底色。保存后手机保留可编辑的缩小副本，只把裁好的小图随设置发送给手表。可在同一页面移除图片。
- TXT、EPUB 文字叠在背景上。PDF 用正片叠底模式显示，白纸区域可看到背景，彩色内容也可能变暗。放大原图可查看原色。
- PDF 默认裁边、按可用高度分屏。「PDF 圆角保护」上下独立调节 0 至 44 点，默认各 24 点。点数值两侧的减号、加号逐点调节，长按可连续调整。上下都调为 0 可恢复全屏贴边。手表书架全局设置、PDF 阅读菜单和手机设置均可调整，文字书不受影响。点上方三分之一可切换「显示原始整页」、跳页或「放大原图」。放大模式用表冠调节 1 至 6 倍，拖动查看细节。
- 已移除 PDF 生成文字版功能。已导入的 PDF 和已生成的 TXT 可继续阅读。
- TXT 和 EPUB 文字支持字号、行距、段距、字距、边距和主题同步。输入文件上限 80 MiB，传输包上限 128 MiB。

## 构建与验证

仓库工作流使用 XcodeGen 从 `project.yml` 重建工程并运行 `python3 scripts/fix_embed.py`。若用此方式改标识，请同步修改 project.yml。GitHub Actions 工作流 Build WristReader (unsigned) 会编译设备版本、运行 iOS 模拟器 XCTest，导出未签名包与日志。

模拟器检查包括表冠位移、反向翻页、旧偏好兼容、触摸分区、圆角文字分页、PDF 分段和书签。仍需在配对手表上确认时钟隐藏、手势响应、表冠手感和实际传书。
参考实现及平台说明见 [HackerNewsWatch](https://github.com/wieslawsoltes/HackerNewsWatch)、[WatchOs-Pdf-Reader](https://github.com/JvAlm71/WatchOs-Pdf-Reader)、[Apple 双指互点](https://developer.apple.com/documentation/watchos-apps/enabling-double-tap) 和 [watchOS 时钟显示的社区实践](https://medium.com/@zj56789012/how-to-hide-time-on-apple-watch-9893ed0eff09)。

本项目基于 MarjoeFinn/Awread，沿用 GPL-3.0 许可，详见 LICENSE。功能设计参考 [阅读](https://github.com/gedoor/legado)。第三方依赖 ZIPFoundation 使用 MIT 许可。
