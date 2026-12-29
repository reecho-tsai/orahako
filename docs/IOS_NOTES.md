# iOS 原生壳

仓库包含 Capacitor iOS 工程和 Orahako 原生能力桥。当前首个目标是个人真机调试，Xcode 工程支持 iOS 16.0 及以上。

## 当前状态

- 工程入口是 `ios/App/App.xcodeproj`
- Web 资源由 Next.js 静态导出生成到 `dist/`，再由 `pnpm exec cap sync ios` 同步到 `ios/App/App/public/`
- `CapacitorView.swift` 在 document-start 注入 `__ORAHAKO_NATIVE_HOST__`
- `OrahakoNativePlugin.swift` 暴露能力发现、租约、调用和事件流
- 已实现 iOS 原生能力
  - secure storage、haptics、geolocation、notification、motion、media playback
  - EventKit 日历同步、课程提醒和 BGTaskScheduler 后台任务注册
  - WidgetKit 课程/考试 Widget 与 App Group 快照
  - iOS 文件图库写入
- iOS Bundle 组合已声明与 Android 默认组合相同的能力集合

## 模拟器逐项验收记录

本轮验收日期为 2026-12-29 UTC，使用 Xcode `App` scheme 在 iPhone 17、iOS 27.3 模拟器上执行。模拟器 UUID 为 `028DBCDB-403F-4AFD-8DF0-6E9CFB248FAD`。

### 启动与桥接

- Xcode 构建通过，应用成功安装并运行。
- 完成首次启动向导，选择“仅本地运行”并进入演示模式。
- 在“关于”页面进入 Debug Lab。
- Debug 概览显示 `原生应用`、宿主平台 `ios`、`15 项能力`，设备信息为 `Apple · iPhone18,3 · 27.3`。
- 登录页曾使用测试账号验证真实学校登录，接口返回未识别的登录流程异常，未将账号信息写入代码或文档。为隔离原生能力，后续验收使用演示模式。

### 能力调用结果

以下调用均从 Debug Lab 发起，结果卡片显示成功：

| 能力 | 调用 | 结果 |
| --- | --- | --- |
| `calendar.sync@1` | `checkPermissions`、`requestPermissions` | 调用成功，拒绝系统日历权限后返回 `granted: false` |
| `notifications.core@1` | `checkPermissions`、`requestPermissions` | 调用成功，拒绝系统通知权限后返回 `granted: false` |
| `reminders.classes@1` | `checkLiveUpdateSupport`、`debug` | 调用成功，模拟器返回 `supported: false`、`scheduled: false` |
| `native.geolocation@1` | `checkPermissions` | 调用成功，模拟器返回 `granted: false` |
| `native.motion@1` | `getCapabilities` | 调用成功，模拟器返回传感器不可用，间隔配置为 16–1000 ms |
| `native.media-playback@1` | `getState` | 调用成功，初始状态为 `idle`，无当前音轨 |
| `background.tasks@1` | `status` | 调用成功，任务列表为空 |
| `widgets.generic@1` | `list` | 旧版构建调用成功，返回 `schedule` 和 `exam`，本次修复后补齐四个 Widget ID |
| `native.ota@1` | `current` | 调用成功，当前版本为内置版本 |

Debug 概览同时确认以下能力已被宿主注册：

`native.webview@1`、`native.files@1`、`native.secure-storage@1`、`native.haptics@1`、`native.geolocation@1`、`notifications.core@1`、`native.motion@1`、`native.media-playback@1`、`calendar.sync@1`、`reminders.classes@1`、`background.tasks@1`、`widgets.generic@1`、`widgets.schedule@1`、`widgets.exam@1`、`native.ota@1`。

模拟器未执行文件图库写入、远程音频加载、日历写入和 OTA 切换等有副作用的按钮。真机验收仍需在个人 iPhone 上重新执行权限授权、EventKit 写入、定位和传感器采样。

模拟器使用未签名构建或 `Sign to Run Locally` 时，Keychain 可能没有 `application-identifier` entitlement。此时二次验证完成后保存 CAS 凭据会返回 `OSStatus error -34018`（`errSecMissingEntitlement`），短信流程本身已经成功。个人 iPhone 必须在 Xcode 中选择自己的 Development Team 并使用自动签名运行，不能使用 `CODE_SIGNING_ALLOWED=NO` 的构建来验证 secure storage。

### 本轮修复

Capacitor 9 会在 `webViewConfiguration(for:)` 返回后替换 `WKUserContentController`。原生桥脚本改为在 `webView(with:configuration:)` 中注入，确保宿主桥在 Capacitor 初始化完成后仍然存在。对应提交为 `fae48e42`。

## 小组件修复记录

- Widget Extension 的最低 iOS 版本从 Xcode 模板误写的 27.3 改为 16.0，并对 iOS 17 的 `containerBackground` 保留了 iOS 16 的背景实现。
- Widget Bundle 现在包含 `schedule`、`tomorrow`、`exam` 和 `exam-compact` 四个实际 ID，与课程和考试插件的同步列表一致。
- iOS 原生宿主的 Widget 列表与清理逻辑已同步这四个 ID。
- Widget 快照现在能读取课程名称、教室、考试名称、考试时间和考试地点。课程 Widget 会按当前日或明日筛选课程，考试 Widget 会显示首场考试摘要。
- 在 iPhone 17、iOS 27.3 模拟器的主屏添加 Widget 界面中，已实际发现课程、明日课程、考试安排和近期考试四个入口，课程与明日课程均提供小号和中号预览。通过未签名 `simctl` 安装时 App Group 不可用，因此主屏现有 Widget 显示占位内容，签名运行后才会读取真实快照。
- 之前的模拟器构建只返回 `schedule` 和 `exam`，所以 `tomorrow` 和 `exam-compact` 会出现空白或无法添加。这是本次修复的直接原因。

## 通知权限修复记录

- iOS 已拒绝通知权限时，初始化向导不再只显示无效的“重试”。按钮会切换为“去设置”，调用系统设置入口，返回应用后会重新检查授权状态。
- 在模拟器中实际验证了“开启”失败后的“去设置”路径。模拟器权限已处于拒绝状态，iOS 不会再次弹出原生授权框，这是系统行为。首次运行或在系统设置中恢复通知权限后，应用会显示“已开启”。

## 真机调试

在仓库根目录执行：

```sh
pnpm install
pnpm run build
pnpm exec cap sync ios
pnpm exec cap open ios
```

在 Xcode 中选择 `App` target，设置自己的 Development Team 和签名证书，连接 iPhone 后运行。首次运行时按系统提示授予通知、定位、照片、日历或运动权限。Widget Extension 使用 App Group `group.me.uwen.orahako`，需要让主 App 和 Extension 使用同一开发团队。

不依赖 Xcode 界面时可以验证模拟器编译：

```sh
env HOME=/private/tmp \
  CLANG_MODULE_CACHE_PATH=/private/tmp/orahako-clang-cache \
  SWIFT_MODULECACHE_PATH=/private/tmp/orahako-swift-cache \
  xcodebuild \
    -project ios/App/App.xcodeproj \
    -scheme App \
    -sdk iphonesimulator \
    -configuration Debug \
    -destination 'generic/platform=iOS Simulator' \
    CODE_SIGNING_ALLOWED=NO \
    -derivedDataPath /private/tmp/orahako-derived \
    build
```

## 能力边界

桥接遵循同一套 SDK 契约，具体语义按 iOS 系统规则实现：

- Android 的 APK 下载/安装在 iOS 上返回不可用错误，因为 iOS 不允许宿主安装 APK
- iOS 使用系统通知中心，没有 Android 通知 channel、精确闹钟和电池优化豁免，因此对应查询返回 iOS 语义
- 课程提醒使用 `UNCalendarNotificationTrigger`
- 日历写入使用 EventKit，并按 namespace 保存事件映射
- 背景任务使用 `BGAppRefreshTask`。系统决定实际唤醒时间，任务脚本在 `JavaScriptCore` 中执行
- Widget 由独立 `OrahakoWidgetsExtension` 提供，主 App 只写入 App Group 快照并请求刷新
- OTA 能力保留统一契约和状态接口。iOS 调试壳只缓存下载包，不执行动态代码替换，`reload` 会返回受限原因。发布到 App Store 前必须继续保持这一限制

## 变更后验证

至少运行：

```sh
pnpm run test
pnpm run typecheck
pnpm run format:check
pnpm run verify-architecture
pnpm run lint
```

涉及 iOS 工程时再运行上面的 `xcodebuild`。真机调试完成后再提交 UI 与权限交互改动，避免把个人签名信息提交到仓库。
