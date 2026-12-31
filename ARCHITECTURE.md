# Finder Actions 技术维护手册

由 AI 维护。产品取舍与授权见 [AGENTS.md](AGENTS.md)。历史实机经验单独标明。第六节区分隔离回归与真实 Finder 验收。接手时用当前源码、工程和工作流核对，行为变化后同步改写对应章节，删除已失效的判断。

## 1. 从用户动作找到代码

| 入口 | 当前职责 | 跨进程边界 |
| --- | --- | --- |
| [AppDelegate](FinderActions/AppDelegate.swift) | 区分打开设置与收到 URL，管理窗口和退出 | 非沙盒宿主负责执行 |
| [SettingsView](FinderActions/SettingsView.swift) | 初始化、启停、排序、导入、位置、语言和诊断导出 | 宿主写共享偏好 |
| [ScriptCatalog](FinderActions/ScriptCatalog.swift) | 准备目录、安装、扫描、导入、定位可执行文件 | 操作目录和文件系统 |
| [FinderActionDefinition / FinderActionStore](Shared/FinderActionDefinition.swift) | 操作模型及有序列表编解码 | 两个 target 共用源码，各有进程状态 |
| [FinderSync](FinderActionsExtension/FinderSync.swift) | 注册目录、生成菜单、解析点击目标、转发请求 | 沙盒扩展只读偏好，不运行脚本 |
| [FinderActionRunner](FinderActions/FinderActionRunner.swift) | 解析请求、重查启用项、启动进程、采集输出 | 每次只传一个路径参数 |
| [Diagnostics](Shared/Diagnostics.swift) | 开关与统一日志 | 两进程共用 subsystem |

### 一次右键请求

1. 扩展只处理容器和项目上下文菜单。构建前同步偏好，按启用顺序生成菜单，空列表返回 nil。`MenuActionTags` 为每个 ID 分配固定的 `NSMenuItem.tag`，在该扩展实例内不回收。点击时用当前启用项核对，未识别或已移除的 tag 直接取消。不可按新数组下标解释旧菜单。
2. 取 `selectedItemURLs()?.first`，没有选中项再取 `targetedURL()`，都没有就放弃。用 `URLComponents` 编码 `finder-actions://open?action=<id>&path=<absolute-path>`，通过 `NSWorkspace` 非激活打开。
3. 宿主以 accessory 启动。当前用短暂延迟等 URL 回调，未收到时切到 regular 并显示设置。`AppDelegate` 由 `@MainActor` 隔离，`HostLifetime` 在主线程区分启动等待、设置窗口和未完成的 URL 批次。每批在后台按顺序执行，批次可并发。只有窗口未打开且所有批次完成时才退出。直接重新打开应用可转入设置模式。
4. Runner 同步偏好，核对 scheme、host、唯一的 action 与 path，拒绝相对路径和空字节。匹配已启用 ID，复查目录、脚本和内置内容后用 `Process.arguments = [path]` 直接启动。URL 不能证明点击来源。

**历史实机经验**：Finder 跨进程传递曾丢失 `representedObject`，造成菜单可见但点击无响应。更换映射方式需在 Finder 真点。保持 `activates = false`，避免宿主抢焦点。目标应用激活仍可能有视觉变化。延时只反映当前实现，不能证明请求类型。

## 2. 脚本的三种进入方式

仓库 [Actions/](Actions/) 作为文件夹资源打包。宿主使用 `~/Library/Application Support/Finder Actions/Actions`。`ScriptCatalog.live` 按调用创建实例，避免跨线程共享持有偏好对象的静态实例。打开设置、导入和刷新共用 `ScriptCatalog.refresh(importing:)`。打开脚本文件夹只请求 Finder 显示目录。

| 条件 | 当前代码结果 |
| --- | --- |
| 设置初始化，尚无保存的操作数据 | 只启用安装成功或内容与当前随包资源一致的内置脚本 |
| 已有列表，包括主动保存的空数组 | 按旧 ID 顺序取当前定义，去掉缺失、失效或冲突项。配置解码或目录读取抛错时不回写，禁用设置中的列表编辑，允许重试刷新 |
| 设置内主动导入 | 复制到运行目录，拒绝同名，设置执行权限，验证后追加并保存。原文件不再被引用 |
| 手动放入后刷新 | 新文件进入可添加列表，已有启用项按 ID 更新。移除菜单项不删脚本 |
| 内置文件不同或目标不安全 | 核对上次安装摘要，无法证明是未修改副本时保留原件，在设置中列名并排除。改名后刷新，再手动加入 |

脚本是 UTF-8 文本，首行以 `#!` 开头。第二、三行分别取中文、英文注释摘要，允许省略。只写英文时第二行留 `#`。显示名去最后一个扩展名，ID 为 `script.<完整文件名>`。摘要缺失回退另一语言，都缺失就隐藏。文件名决定身份，内容允许编辑。内置 Alacritty 和 Code 自行把文件转成父目录，Swift 不做此转换。

安装记录 `installedBuiltInDigests` 仅存宿主标准偏好，按文件名记录随包内容的 SHA-256。与本版逐字节相同的文件可直接确认。摘要只用于判断旧副本能否更新，不是对用户脚本的授权。安装和导入在同目录暂存并验证，新增用 `renamex_np` 的 `RENAME_EXCL`，升级在替换前再次比对旧内容。中途失败时不先删旧件。单个文件原子发布，整个目录和偏好不构成一次事务。

目录准备检查当前用户所有、非链接、目录类型，设置为 `0700`。扫描先核对普通文件、所有者、组与其他人不可写及脚本格式，只为缺少执行权限的合格脚本设置 `0755`。执行时复核目录类型与所有者、文件名与 ID、文件类型、所有者、写权限和执行权限。内置脚本必须与当前随包内容一致，升级后若首次调用无响应，先打开设置完成更新或处理冲突。检查与运行之间仍有竞态，不防御完全控制同一账户的攻击者。

## 3. 状态、设置和 Finder 覆盖

共享域 `io.github.qvgz.FinderActions.Shared`。检查 [宿主常量](FinderActions/AppConstants.swift)、[扩展常量](FinderActionsExtension/AppConstants.swift) 和 [扩展 entitlement](FinderActionsExtension/FinderActionsExtension.entitlements)。扩展启用 App Sandbox，通过共享偏好只读临时例外访问，避免依赖带 Team ID 的 App Group。保存后通过 `CFPreferencesAppSynchronize` 或 `UserDefaults.synchronize()` 同步，扩展构建与点击时同步读取。同步不能保证两次读取属于同一版本。

| 键 | 语义与维护点 |
| --- | --- |
| `localizedScriptActions` | JSON Data，有序数组。保存 ID、名称、双语摘要和脚本文件名。键与编解码在共享 Store |
| `monitoredDirectories` / `monitoredDirectoriesConfigured` | 路径数组和是否已配置。未配置用主目录、/Applications、/Volumes。已配置空数组表示完全关闭 |
| `interfaceLanguage` | 已保存的有效选择优先，否则按首选语言匹配中文变体，其余英文 |
| `diagnosticsEnabled` | 两端共用的详细日志开关，定义在 Diagnostics |

- 只有把手发起排序，整行接受放置。拖过时调整显示顺序，放下时保存。操作变动不要求重启 Finder。目录变化单独保存，点击应用或有待应用更改时点击完成会调用 `killall Finder`。当前忽略启动错误，不能据此确认 Finder 已重启。
- 扩展用登录用户信息获取真实主目录。递归监控不能可靠跨挂载点，需额外注册配置范围内的已挂载非隐藏宗卷，监听挂载、卸载和改名。验证 /Volumes 时要进入实际宗卷子目录。
- **历史实机经验**：Keka 等其他扩展、OneDrive、iCloud Drive 及启用云同步的桌面与文稿可能影响菜单覆盖。先用普通本地目录对照。直接注册宗卷可能改变收藏栏图标，收藏指向宗卷的软链接是已有折中。不要承诺所有系统版本表现一致。

## 4. 排障从最后一个可观察事件开始

详细日志默认关闭。开启后统一日志以 `.public` 写入，可能包含目录、操作列表、完整 URL、目标和脚本输出。设置导出最近七天该 subsystem 的可用记录，附版本、启用项与显示位置，写入桌面 `Finder-Actions-Diagnostics-<时间>.log`。关闭开关不会抹掉先前记录。提示检查后再分享，排障后关闭。

| 现象 | 最小区分方法 |
| --- | --- |
| 没菜单 | 比较普通本地目录与问题位置，依次查扩展启动、注册根、菜单构建和操作数组 |
| 点了没反应或动作不对 | 对比构建时的顺序、点击时的 tag 与 ID、目标、宿主接收和 Runner 拒绝原因 |
| 脚本启动后没效果 | 区分启动失败、脚本退出状态和目标应用自身行为。普通模式只启动不等待，启动成功无法证明业务完成 |
| 仅开启诊断时卡住 | Runner 在后台把两个输出流合并到临时文件，同步等退出，整份读入后分块记录并尝试清理。检查慢脚本、大输出和临时文件失败。设置导出仍在主线程同步等待系统日志进程 |

## 5. 构建与发布基线

- [Xcode 工程](FinderActions.xcodeproj/project.pbxproj) 使用 FinderActions scheme，在工程级统一指定 arm64、macOS 27.0，两个 target 继承。宿主与扩展的 Debug、Release 统一用 Swift 6 语言模式，启用编译期并发检查。本地验证使用 Xcode 27.3 和 Swift 6.4.4，未锁定编译器小版本。当前有宿主和扩展两个 target，尚无测试 target。手动 Ad-hoc 签名，空团队。改标识需联查两个 Bundle ID、[URL 注册](FinderActions/Info.plist)、偏好域、entitlement、日志及文档。
- 按改动选择验证。每个脚本独立跑 `bash -n`，两个 target 分别带 Shared 用 `swiftc -frontend -parse`，工程、plist 和 entitlement 用 `plutil -lint`。Swift 交付用 `xcodebuild -project FinderActions.xcodeproj -scheme FinderActions -configuration Debug build`，对产物运行 `codesign --verify --deep --strict`。使用隔离构建目录，避免覆盖日用安装。隔离测试入口见下节。
- 两条 CI 均使用 GitHub 的 `xcode-27` 镜像，继承工程配置，核验宿主和扩展均仅含 arm64，验证签名，生成 zip 和 SHA-256。[正式发布](.github/workflows/release.yml) 匹配标签模式后再校验精确的 `vMAJOR.MINOR.PATCH`，去 v 作为版本，正式 Release 标 Latest。
- [开发发布](.github/workflows/dev.yml) 仅响应 master push，检出当前 master，版本取 `0.0.<run number>`，覆盖 dev 预发布及固定包，禁止 Latest。说明以可达的最高正式版本为基准，按 date order 列出之后的提交，无标签列最近十条，无新增明确说明。分支与标签事件独立，不做去重。

## 6. 回归与实机验收

[隔离回归](Tests/Regression.swift) 与生产源文件一起编译。从仓库根目录执行，需允许临时偏好域写入。测试使用唯一随机 suite、临时目录和仅记录参数的脚本，不加载日常配置。

```bash
work=$(mktemp -d)
swiftc -swift-version 6 -target arm64-apple-macosx27.0 Shared/*.swift FinderActions/AppConstants.swift FinderActions/ScriptCatalog.swift \
  FinderActions/FinderActionRunner.swift Tests/Regression.swift -o "$work/regression" &&
  "$work/regression"
```

| 回归入口 | 必须同时观察到 |
| --- | --- |
| 启用与菜单 | 首次只选内置，手动放入待选，主动导入追加。菜单重排后保留原 ID，移除后旧 tag 失效 |
| 文件发布 | 未修改副本正常更新。无效升级保留旧内容，未知副本、改过的脚本及同名目录中的文件保持原样 |
| URL 和执行 | 相对路径、重复参数和链接目录零启动。含中文、引号、空格、& 和 # 的路径原样传给真实子进程一次 |
| 配置 | 目录异常和损坏数据均保留原始配置，主动清空重开仍空 |
| 宿主状态 | 冷启动多批次等最后一批退出，打开设置后处理 URL 不退出，主动关闭或重新打开有独立对照 |

实机补验限自动化无法证明的部分。获准安装后先在设置已打开且有待应用的位置更改时触发右键，确认窗口、位置和焦点，再单独测试冷启动和连续点击。验证文件、文件夹、空白、多选、排序与焦点，位置清空和外置宗卷重新挂载。语言用隔离配置对照中文、非中文和手动覆盖。诊断开关及导出仅用无敏感内容的样例。记录实际系统版本、结果与未覆盖项，不能用源码推断替代实测。
