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
