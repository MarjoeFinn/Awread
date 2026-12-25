# Awread · 腕阅 0.1

面向 Apple Watch 42mm 的独立离线阅读器。iPhone 端只负责书架、文件导入、同步和排版配置；手表端负责阅读，不需要手机、网络、ChatGPT 或 AI 额度。

## 已编写的功能

- 导入无 DRM EPUB、TXT、PDF。EPUB 按 OPF spine 顺序阅读正文，并保留书中 JPEG、PNG、GIF 等内嵌光栅插图；插图在相邻正文之间显示独立图片页。点图打开大图，数码表冠缩放 1–6 倍、触屏拖动检查局部，支持重置。SVG 向量元素本版不直接渲染；SVG 包装内嵌光栅图尽量识别。加密文档不支持。
- TXT：UTF-8、UTF-16 LE/BE、GB18030（含 GBK/GB2312）、Big5、Shift-JIS、EUC-JP、EUC-KR、Windows-1252、ISO-8859-1。自动识别优先 BOM/UTF-8，旧编码自动判别存在歧义，可导入前手动选。自动识别常见中文“第…章/节/卷”和英文 Chapter 标题。
- PDF：保留原始 PDF 数据，在 Watch 上使用 Core Graphics 逐页渲染；支持固定版式浏览、单页全屏、缩放拖动、页码跳转。PDF 不做文字重排或 OCR。
- WatchConnectivity 后台传文件，接收后原子保存本地；书架目录独立元数据，按选中的书加载，避免启动时加载所有 PDF。
- 文字分页使用 Core Text 的实际排版计算，保留 UTF-16 位置并调整组合字符边界；字号、字体、行距、段距、字距、页边距、对齐、粗体、黑白/羊皮纸/护眼绿主题从手机同步。
- 手表：支持官方 watchOS 11+ Double Tap（食指拇指互点两下）作为下一页主动作、左右滑动、触屏按钮、表冠翻页；图片模式表冠改为缩放。目录跳转、书籍删除、上次位置保存。需手表及系统支持并启用 Double Tap（不是模拟任意手势）。
- 纯本地阅读，无书源、账号、服务器、外部资源下载、联网 AI、广告。书籍数据上限：原始输入 80 MiB，传输包 128 MiB；图片/单章解压设有上限。大体积 PDF、极长书籍暂须实机性能测试。

功能设计参考 [阅读（Legado）](https://github.com/gedoor/legado)，本项目是独立 SwiftUI / Core Text 实现，不直接搬运 Android Kotlin 代码或书源规则。第三方依赖 ZIPFoundation（MIT），通过 Swift Package Manager 引入。Awread 源码采用 GPL-3.0 开源许可（见 LICENSE）。

## 在没有自己的 Mac 时构建

1. 把全部项目文件（包括隐藏目录 `.github/workflows`）提交到一个新的 GitHub 私有仓库。
2. 在 GitHub Actions 启用工作流，运行 **Build WristReader (unsigned)**。它使用 GitHub 的 macOS 26 运行器与 Xcode，生成原生 Xcode 工程，编译 iPhone + Watch 两个设备版本，运行所附 XCTest，并输出未签名 IPA 和日志。
3. 在 Actions Run 的 Artifacts 下载 `WristReader-unsigned-and-logs`。**这不是已签名/可直接安装的 IPA。** 需为 iPhone 容器和嵌入式 Watch App 分别签名，使用一致的开发者 team、正确的 provisioning profiles 和嵌套 bundle ID；不要把私钥、P12 密码或 App Store Connect 密钥放进源码。
4. 默认 iPhone Bundle ID 是 `com.marjoe.wristreader`，Watch 为 `com.marjoe.wristreader.watchkitapp`。签名换 ID 时两个 ID 和 WKCompanionAppBundleIdentifier 必须对应。
5. 有自己的签名方案时可使用经双方确认的安装流程；若使用 TestFlight，还需要 Apple Developer Program 会员、App Store Connect 应用记录、正确签名归档及上传。未实际签名安装前不声称真机可运行。

本地 Mac 可用：`brew install xcodegen && xcodegen generate && python3 scripts/fix_embed.py`，打开 WristReader.xcodeproj，选择 iPhone 或 Apple Watch 目标，配置开发者团队签名后构建。

## 当前验证情况

- 源码文件、工作流 YAML、资源 JSON 和 Python 工具在 Linux 上做了静态结构检查。
- GitHub Actions macOS/Xcode 构建及 XCTest **尚待运行**。Apple Watch 真机的 WatchConnectivity、双捏合翻页、旋钮、字号和 PDF 局部放大 **尚未实机验证**。模拟器无法确认真实的 WatchConnectivity 文件传输及硬件手势。
- 验收：iPhone 导入 UTF-8 / GB18030 / Big5 TXT、包含图片的 EPUB、带文字和图像的 PDF；等同步后断开网络，在 Watch 逐页读，双捏合、表冠、触屏翻页，点图→放大→拖动→返回原位，修改手机设置后同步并保持原阅读位置；退出重开检查进度；观察较大 PDF 的内存和掉帧。测试书可用自己有权提供的文件。
