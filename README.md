# DouyinInsChat

抖音私信聊天页「Ins 风格化」项目的探针插件。

## v0.0.1 probe（当前）

只读探针，不改任何界面，为后续把聊天页改成 Instagram 风格（自己紫色渐变气泡、对方灰气泡、白底、胶囊输入框）摸清抖音 41.2.0 的真实类名与视图层级。

- 包名 `com.sahil.douyininschat`，只注入抖音 `com.ss.iphone.ugc.Aweme`。
- 纯运行时 swizzle（`method_setImplementation`），不依赖 Substrate，LCSign 注入 IPA 也可用。
- 被动 hook `UIViewController -viewDidAppear:`：当 VC 类名含 `IM` / `Chat` / `Message` 时（每类每启动一次），把以下内容同步落盘到沙盒 `Documents/DouyinInsChat.log`：
  1. VC 类名与父类链；
  2. view 递归层级转储（类名 + frame，深度 ≤12、每层子视图 ≤60、总量 ~200KB 截断注明）；
  3. 层级内全部 `UITableViewCell` / `UICollectionViewCell` 子类名（气泡 cell 候选）；
  4. 首次转储附全量 ObjC 类名过滤清单（`*IM*`、`*AWEIM*`、`*Bubble*`、`*MessageCell*`、`*Chat*`，排序去重并注明总数）。
- 设置页注入一行「Ins 探针：导出日志」（`AWESettingsViewModel.sectionDataArray` 注入，标识 `DouyinInsChat.Settings`），点开用系统分享面板导出日志文件；日志不存在时分享即时生成的类清单文本。
- 全部枚举/转储带 `@try/@catch` 与 nil 守卫，转储在主线程异步执行。

## 构建

GitHub Actions（macos-15-intel + Theos）构建 rootless deb，产物见 Actions artifacts：`DouyinInsChat-rootless-deb`、`DouyinInsChat-dylib`。

**未真机验证。**
