# 僧帽档案 · Sengmao Archive

僧帽档案是一款使用 Flutter 开发的离线日记应用。记录保存在设备上，可以从免密码日常空间开始，也可以在高级设置中启用使用独立密码的私人空间。

## 下载与安装

从 [GitHub Releases](https://github.com/duyingg/localdiary/releases) 下载适合设备的安装包。Android 包名是 `com.localdiary.app`。

- **Android**：下载并打开 APK。若已安装使用旧测试签名的版本，Android 不允许覆盖安装。卸载旧版之前，请先导出加密备份，并确认备份可用。
- **Windows**：若 Release 提供 Windows 便携包，解压整个 ZIP 后运行 `OfflineDiary.exe`。当前 Windows 版要求 D 盘可用。

## 功能

- 保存日记、图片、待办和连载，按日期浏览和搜索。
- 使用独立密码保护私人空间，逐篇授权共享。
- 导出加密备份和可见资料包，可在高级设置中配置空间恢复。
- 支持自动锁定、回收站和本地日历。

## 档案与隐私

私人空间记录加密存储。免密码日常空间可由持有档案文件的人打开。恢复卡与加密档案应分开保存。程序尚未接受独立密码学审计。

Windows 将档案放在 `archive-data/` 中。程序从 D 盘运行时，该目录在程序旁边。从其他盘运行时，路径为 `D:\SengmaoArchive\archive-data`。

## 从源码运行

安装满足 [pubspec.yaml](app/pubspec.yaml) 的 Flutter SDK，并使用 `flutter doctor` 检查目标平台工具链。Android 需要 Android SDK 与 JDK，Windows 需要 Visual Studio 的「使用 C++ 的桌面开发」工作负载。使用 Android 模拟器、Android 设备或 Windows 桌面作为目标。

```sh
cd app
flutter pub get --enforce-lockfile
flutter run
```

问题反馈请在 [Issues](https://github.com/duyingg/localdiary/issues) 提交应用版本、平台及复现步骤。请避免附上个人档案、密码或恢复卡。

## 开源许可

项目原创代码使用 [MIT 许可证](LICENSE)。随应用提供的第三方组件遵循各自的许可证。
