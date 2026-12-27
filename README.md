<div align="center">

# PaperCycle

**macOS 菜单栏与 Linux 桌面壁纸轮换 · Bing 每日壁纸**

点击「取图并应用」即可获取 Bing 当日壁纸并尝试设为桌面壁纸，每日模式关闭时也可使用。图片取到后立即保存并出现在「取图记录」中。开启「Bing 每日壁纸」图片源后，达到最低分辨率且未被拉黑的图片会进入「轮换图库」。成功设为壁纸后，当前预览与「最近更换」也会更新。

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-0A0F1E?logo=apple&logoColor=white)](#macos)
[![License MIT](https://img.shields.io/badge/license-MIT-2FE6C8)](LICENSE)
[![Release](https://img.shields.io/github/v/release/lpdink/PaperCycle?label=release&color=4D7CFE)](https://github.com/lpdink/PaperCycle/releases/latest)

</div>

---

## ⬇️ 下载

| 平台 | 最新发布包 |
| :--- | :--- |
| macOS 13+ · Apple 芯片与 Intel | [PaperCycle.dmg](https://github.com/lpdink/PaperCycle/releases/latest/download/PaperCycle.dmg) |
| Linux · Python 3.10+ | [PaperCycle-Linux.tar.gz](https://github.com/lpdink/PaperCycle/releases/latest/download/PaperCycle-Linux.tar.gz) |

Linux 下载从 1.2.0 起提供。[发布记录](https://github.com/lpdink/PaperCycle/releases)

## 安装

### Linux

使用系统 Python 及系统软件包提供的 GTK 3、WebKitGTK 4.1、PyGObject 和 Pillow。请在有 D-Bus 用户会话的图形桌面中运行。

**Arch Linux（含 Niri + DankMaterialShell）**

```sh
sudo pacman -S --needed python python-gobject python-pillow gtk3 webkit2gtk-4.1
```

**Ubuntu 24.04**

```sh
sudo apt install python3 python3-gi python3-pil gir1.2-gtk-3.0 gir1.2-webkit2-4.1
```

启动前确保当前会话能调用对应的壁纸后端。

| 桌面会话 | 壁纸后端 |
| :--- | :--- |
| Niri + DankMaterialShell（DMS） | 正在运行的 DMS 和 PATH 中的 `dms`。DMS 分屏壁纸模式还会调用 `niri` 查询已启用的输出。 |
| GNOME（含 Ubuntu 默认桌面） | `gsettings` 与 GNOME 桌面背景设置。 |
| KDE Plasma | `plasma-apply-wallpaperimage`。 |
| 其他 Wayland 会话 | 正在运行的 DMS、`awww` 或 `swww` 服务，且对应命令在 PATH 中。 |

解压后进入 `PaperCycle`，选择直接运行或安装到当前用户。

```sh
tar -xzf PaperCycle-Linux.tar.gz
cd PaperCycle
./Linux/papercycle       # 直接运行
./Linux/install.sh       # 安装到当前用户并添加应用菜单入口
```

用户安装无需 root。默认启动器位于 `~/.local/share/papercycle/Linux/papercycle`。若设置了绝对路径 `XDG_DATA_HOME`，程序、数据与应用菜单入口都使用该目录。

### macOS

1. 双击 `PaperCycle.dmg`，将 PaperCycle 拖入 `Applications`。
2. 从「应用程序」打开 PaperCycle。若 Gatekeeper 拦截，尝试右键点「打开」。如果仍被拦，在「系统设置 → 隐私与安全性」为刚尝试打开的 PaperCycle 选择「仍要打开」。
3. 点菜单栏里的叠放照片图标展开面板，右键可打开快捷菜单。面板右上角的「打开独立窗口」可查看完整界面。

## 快速上手

- **轮换自己的壁纸**。在「图库」点「添加文件夹」，子文件夹也会扫描。Linux 可用「添加图片」一次选取多张图片。回到「壁纸」点「开始轮换」，在「设置」可调整切换间隔和随机或顺序播放。
- **只换一次 Bing 壁纸**。在「壁纸」点「取图并应用」。如需调整「地区」或「分辨率」，可在独立窗口的 Bing 卡片修改，macOS 菜单栏面板则在「设置」页。可选 4K UHD、1920×1080 或跟随屏幕。「取图记录」按日期从新到旧排列，点击缩略图可换回此前的 Bing 壁纸。
- **每天自动更新**。开启「每日模式」会暂停普通轮换，取当日图片并在本地午夜更新，关闭后恢复原轮换状态。休眠跨过更新时间时会在恢复运行后补取。取图失败时保留已缓存的图片，并在每日模式下自动重试。
- **整理图库**。在「图库」开关图片源，在「设置」调整最低分辨率。右键点击图库缩略图可拉黑图片或定位文件。点击「黑名单」里的图片可恢复，也可在「壁纸」通过「上一张」或「最近更换」换回以前用过的壁纸。

### 后台、登录自启与退出

- **Linux**。关闭窗口后继续在后台轮换。从应用菜单或再次运行启动器可唤回窗口。用窗口右上角的「退出 PaperCycle」或 `Ctrl+Q` 结束进程。设置中的「登录时启动」会写入 XDG 自启项，由桌面会话在登录时后台启动。如果会话不处理 XDG 自启，可使用会话自己的启动机制调用 PaperCycle 启动器的绝对路径，并传入 `--background`。
- **macOS**。关闭设置窗口后仍可从菜单栏唤回。可在设置中开启「登录时启动」，或从菜单栏面板退出。

### 缓存与卸载

- **Linux**。Bing 缓存默认位于 `~/.local/share/papercycle/BingDaily/`，设置和历史保存在同级的 `state.json`。点 Bing 卡片中的「打开 Bing 缓存目录」文件夹按钮可查看缓存。卸载前关闭登录自启并退出。免安装版可删除解压目录。已安装版可运行下列命令移除程序和桌面入口，保留设置、历史、缓存及原图片。

  ```sh
  case ${XDG_DATA_HOME:-} in
    /*) pc_data=$XDG_DATA_HOME ;;
    *) pc_data=$HOME/.local/share ;;
  esac
  case ${XDG_CONFIG_HOME:-} in
    /*) pc_config=$XDG_CONFIG_HOME ;;
    *) pc_config=$HOME/.config ;;
  esac
  rm -rf -- "$pc_data/papercycle/Linux" "$pc_data/papercycle/Resources"
  rm -f -- "$pc_data/papercycle/LICENSE" \
    "$pc_data/applications/com.abiter.papercycle.desktop" \
    "$pc_config/autostart/papercycle.desktop"
  ```

- **macOS**。Bing 缓存位于 `~/Library/Application Support/PaperCycle/BingDaily/`。关闭登录自启并退出，将 `Applications` 中的 PaperCycle 移到废纸篓即可卸载，保留设置、历史、缓存及原图片。

### 平台限制

- **Linux**。缩略图和图库扫描依赖系统 Pillow 能解码的图片格式，桌面后端也必须能显示该图片。屏幕范围与填充方式由桌面后端决定。应用以独立窗口运行。
- **macOS**。支持填充方式与留边底色、主屏或多屏、镜像时暂缓、菜单栏倒计时。系统的壁纸 API 仅能设置当前 Space。

## 界面预览

独立窗口汇集壁纸、Bing 取图、图库和设置。

![PaperCycle 独立窗口](docs/screenshots/window.png)

macOS 菜单栏面板

| 壁纸 | Bing 每日模式 |
| :---: | :---: |
| ![托盘壁纸页](docs/screenshots/tray-wallpaper.png) | ![托盘每日模式](docs/screenshots/tray-daily.png) |
| **设置** | **图库** |
| ![托盘设置页](docs/screenshots/tray-settings.png) | ![托盘图库页](docs/screenshots/tray-library.png) |

## 从源码构建与自测

```sh
git clone https://github.com/lpdink/PaperCycle.git
cd PaperCycle
```

**Linux** 安装上文的软件包后运行以下命令。GTK 冒烟测试需要图形会话，使用临时数据启动真实界面和缩略图桥接，完成后自动退出。

```sh
python3 -m unittest discover -s Linux -p 'test_*.py'
./Linux/papercycle --smoke-test
./Tools/make_linux.sh                         # build/PaperCycle-Linux.tar.gz
```

**macOS** 需要 Command Line Tools（`swiftc`）与 Python 3。离线自测可用于无需联网和修改桌面的构建验证。

```sh
./build.sh
./build/PaperCycle --offline-test
./Tools/make_dmg.sh                          # build/PaperCycle.dmg
```

在 macOS 图形会话中还可运行 `./build/PaperCycle --selftest`（含真实网络取图和壁纸设置往返测试），或运行 `./build/PaperCycle --render-previews out/` 生成界面预览。源码安装及启动可用 `./build.sh --install --run`。

## 架构

两端共用 `Resources/ui.html` 的液态玻璃风格界面和缩略图协议。macOS 使用 Swift、AppKit 与 WKWebView，通过 `NSWorkspace` 设置壁纸。Linux 使用 Python、GTK 3 与 WebKitGTK，通过当前桌面会话的壁纸后端应用图片。

产品形态借鉴 [magpie](https://github.com/yetone/magpie)。
Bing 取图方式借鉴 [niumoo/bing-wallpaper](https://github.com/niumoo/bing-wallpaper)。

## 许可

[MIT](LICENSE) · 壁纸版权归各自作者所有（Bing 每日图仅供桌面壁纸使用）
