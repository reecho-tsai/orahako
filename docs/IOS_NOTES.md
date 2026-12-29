# iOS 原生壳前置准备

仓库已经包含 Capacitor iOS 工程骨架。当前目标是让静态导出的 Web 应用能够在 Xcode 中编译和启动，原生能力桥接属于后续阶段。

## 当前状态

- 使用 `@capacitor/ios`、`@capacitor/core` 和 CLI 9.2.x
- 使用 Swift Package Manager，工程入口是 `ios/App/App.xcodeproj`
- iOS 最低部署版本为 16.0
- Web 资源仍由 Next.js 静态导出生成到 `dist/`
- `ios/App/App/public/` 是同步产物，已加入 iOS 工程的忽略规则

## 本地工作流

在仓库根目录执行下面的命令。

```sh
pnpm install
pnpm run build
pnpm exec cap sync ios
pnpm exec cap open ios
```

修改前端代码后，需要重新运行 `pnpm run build` 和 `pnpm exec cap sync ios`，再从 Xcode 运行 App scheme。签名、Bundle Identifier 和真机配置在 Xcode 的 target 设置中完成。

不依赖 Xcode 界面时，可以用下面的命令验证模拟器编译。

```sh
xcodebuild \
  -project ios/App/App.xcodeproj \
  -scheme App \
  -sdk iphonesimulator \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO \
  build
```

## 原生能力边界

Android 和 HarmonyOS 已经各自注入 `__ORAHAKO_NATIVE_HOST__`。iOS 工程目前只提供 Capacitor WebView 壳，尚未实现对应的 Swift Host Bridge，因此运行时会按 Web Host 处理，iOS 专属原生能力暂不可用。

后续实现 Swift 桥接时，需要保持 `NativeHostBridge` 的平台契约，并为能力清单、HTTP、应用生命周期和设备信息提供 iOS 实现。新增能力还要同步插件清单、组合配置和宿主验证，不能在插件侧单独补兼容逻辑。
