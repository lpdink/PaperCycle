<div align="center">

# PaperCycle

**macOS 菜单栏壁纸轮换 + Bing 每日壁纸**

把你的图片文件夹变成自动轮换的桌面壁纸；一键开启「每日模式」，每天自动换上 Bing 每日美图——
就像给 macOS 装上了它一直没有的 Bing 壁纸客户端。

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-0A0F1E?logo=apple&logoColor=white)](#安装)
[![License MIT](https://img.shields.io/badge/license-MIT-2FE6C8)](LICENSE)
[![Release](https://img.shields.io/github/v/release/lpdink/PaperCycle?label=release&color=4D7CFE)](https://github.com/lpdink/PaperCycle/releases/latest)

</div>

---

## ⬇️ 一键下载

<div align="center">

### [💿 点我下载最新版 PaperCycle.dmg](https://github.com/lpdink/PaperCycle/releases/latest/download/PaperCycle.dmg)

标准 macOS 磁盘映像 · 链接永远指向最新 release · 无需编译
（也可以去 [Releases 页面](https://github.com/lpdink/PaperCycle/releases/latest) 看更新说明）

</div>

## 安装（三步）

1. **双击** 下载到的 `PaperCycle.dmg`，挂载出安装窗口
2. **拖拽** 窗口里的 PaperCycle 图标到右边的 Applications 文件夹（窗口内有箭头指引）
3. **首次打开**：在 app 上 **右键 → 打开** → 弹窗里再点「打开」
   （因为未做 Apple 公证，直接双击会被 Gatekeeper 拦；右键打开一次后即可正常双击）
   如果仍被拦，终端执行一次：
   ```sh
   xattr -dr com.apple.quarantine /Applications/PaperCycle.app
   ```

打开后菜单栏会出现一个「叠放照片」图标：**左键**展开控制面板，**右键**快捷菜单。没有 Dock 图标，安静常驻。

## 界面预览

独立设置窗口：当前壁纸 / 倒计时 / Bing 每日卡片 / 文件夹 / 节奏 / 行为 / 完整图库

![独立设置窗口](docs/screenshots/window.png)

托盘面板（左键菜单栏图标展开，三个页签）：

| 壁纸页：预览 · 倒计时环 · 历史回退 | Bing 每日模式：日期徽标 · 午夜倒计时 |
| :---: | :---: |
| ![托盘壁纸页](docs/screenshots/tray-wallpaper.png) | ![托盘每日模式](docs/screenshots/tray-daily.png) |
| **设置页：间隔 / 顺序 / 填充 / 行为** | **图库页：文件夹管理 · 缩略图速切** |
| ![托盘设置页](docs/screenshots/tray-settings.png) | ![托盘图库页](docs/screenshots/tray-library.png) |

## 快速上手

- **换自己的壁纸**：面板「图库」页 → 添加文件夹（支持子文件夹）→ 回「壁纸」页点「开始轮换」
- **Bing 每日壁纸**：面板「设置」页或独立窗口 → 打开「每日模式」开关 → 立即取今日图并应用，
  之后每天 00:00 自动换新一天的图（合盖错过会在唤醒时补取）
- **节奏随便定**：1 分钟到 1 天任意间隔；随机不重复 / 顺序循环；暂停会冻结倒计时，继续接着走
- 独立窗口（面板右上角 🖥 按钮）：完整图库网格、右键拉黑 / 定位、黑名单恢复、今日统计

## 功能一览

**轮换引擎**
- 任意间隔：秒 / 分钟 / 小时 / 天（1–999，下限 5 秒）+ 常用预设
- 洗牌袋随机：一轮内不重复、不连续重复；或顺序循环
- 暂停冻结剩余时间；继续从冻结处倒计时、不立即换图
- 睡眠唤醒补偿：合盖过期，开盖立即补换
- 投屏 / 镜像自动暂缓（可关），避免共享屏幕时社死
- 多显示器同图 / 仅主屏；外接屏热插拔自动补设
- 填充：填满裁切 / 完整留边 / 居中 / 拉伸 + 留边底色自选

**图库**
- 递归扫描子文件夹；PNG / JPG / HEIC / HEIF / WebP / TIFF / BMP / GIF / AVIF
- 跨文件夹去重、隐藏文件跳过、最低分辨率过滤（1080p / 2K / 4K / 跟随屏幕）
- 失效文件夹报错不崩；拉黑 / 恢复；历史回退「上一张」

**Bing 每日模式** 🌏
- 每天 00:00 自动取 Bing 每日图并更换；唤醒补取；失败 30 分钟自动重试
- 8 个市场可选（zh-CN / en-US / ja-JP / en-GB / de-DE / fr-FR / en-IN / pt-BR）
- 分辨率：4K UHD / 1920×1080 / 跟随屏幕
- 今日图预览 + 标题 + 版权信息；往期每日图缓存可回看应用
- **取到的每日图自动入库**：作为内置图库源「Bing 每日壁纸」加入轮换池，可随时手动切换/参与随机
- 开启时挂起普通轮换，关闭即恢复原轮换状态

**托盘与窗口**
- 面板三页签：壁纸（预览 / 倒计时环 / 立即更换 / 暂停 / 上一张 / 拉黑 / Finder / 历史条）、图库、设置
- 独立窗口：完整图库网格 + 右键菜单 + 黑名单 + 统计
- 菜单栏倒计时文字（可开关）、换壁纸图标闪烁、登录自启、配置 / 历史持久化

## 常见问题

**Q：被 Gatekeeper 拦截？**
A：见安装第 3 步（右键打开一次，或 xattr 命令）。

**Q：为什么另一个桌面的壁纸没换？**
A：macOS 公开 API 只能设置**当前 Space** 的壁纸，这是系统限制；切换桌面后该桌面仍用它自己的壁纸。

**Q：没网的时候每日模式会怎样？**
A：保留上一次已下载的每日图；取图失败每 30 分钟重试，恢复网络后自动补上。

**Q：每日图存在哪？**
A：`~/Library/Application Support/PaperCycle/BingDaily/`（面板里「缓存目录」按钮可直接打开）。

**Q：会联网上传我的东西吗？**
A：不会。唯一网络请求是向 Bing 拉取每日图；其余全部本地。

## 从源码构建

需要 macOS 13+ 与 Command Line Tools（`swiftc`）：

```sh
git clone git@github.com:lpdink/PaperCycle.git
cd PaperCycle
./build.sh --install --run     # 编译 + 图标 + 组装 + 签名 + 安装 + 启动
./Tools/make_dmg.sh            # 另出标准安装映像 build/PaperCycle.dmg（拖拽安装窗口）
```

测试：

```sh
./build/PaperCycle --selftest                # 44 项自测：引擎/扫描/持久化/壁纸API往返/Bing取图(真实网络)
./build/PaperCycle --render-previews out/    # 离屏 UI 快照 + 17 项真实点击链路 QA
PAPER_CYCLE_SMOKE=1 ./build/PaperCycle       # 活体冒烟：托盘 + 面板 + 窗口
```

## 架构

借鉴 [magpie](https://github.com/yetone/magpie) 的产品形态与渲染路线（原生托盘壳 + 系统 WebView 渲染 Web UI），
去掉跨平台包袱，纯 Swift 实现：

- **分发**：`Tools/make_dmg.sh` 用 dmgbuild 生成 UDZO 压缩 DMG（含拖拽安装背景、Applications 快捷方式、卷图标），双击挂载即拖即装
- **AppKit 壳**：`NSStatusItem` + 固定尺寸锚定 `NSPanel`（nonactivating，首次点击即生效）+ 独立 `NSWindow`
- **WKWebView 渲染**：`Resources/ui.html` 单文件双布局；JS→Swift 消息桥、Swift→JS 状态推流；
  缩略图自定义 `pcimg://` scheme（CGImageSource 解码 + 缓存）
- **原生引擎**：`NSWorkspace` 写壁纸；`Store` 单一状态源；扫描 / 轮换 / 午夜调度为可测纯逻辑
- **Bing 取图**：`HPImageArchive.aspx` 接口 + `urlbase` 拼分辨率，方式借鉴
  [niumoo/bing-wallpaper](https://github.com/niumoo/bing-wallpaper)（该项目为 Java 归档站，无 macOS 客户端）

## 许可

[MIT](LICENSE) · 壁纸版权归各自作者所有（Bing 每日图仅供桌面壁纸使用）