# 开发指南

[English](development.md) · **简体中文**

## 构建与运行

构建需要 Python 3。要与 [CI](../scripts/lib/release/ci_prepare.py) 保持一致，请使用 Xcode 27、macOS SDK 27 和 Swift 6.4 或更高版本。应用支持 macOS 14 及以上版本。除非另有说明，以下命令都在仓库根目录运行。

```sh
./scripts/app.py run
```

`run` 使用 SwiftPM 构建并启动 `dist/dev/BigBang.app`，默认采用 Debug 配置、本机架构和自动签名。构建成功后会重启已运行的开发版。如果其他路径下有相同包标识符的应用正在运行，请先退出。应用参数放在 `--` 之后。Codex 的 Run 操作也使用这条命令。

只构建时运行 `./scripts/app.py build`。要在 Xcode 中调试，打开 [BigBang.xcodeproj](../BigBang.xcodeproj)，选择 **BigBang** 方案。Xcode 默认使用本地 [Swift 包](../Package.swift)和临时签名。Universal 打包、签名和发布预演见[发布指南](releasing.zh-Hans.md)。

## 产品验证

运行 `./scripts/app.py test` 执行离线 Swift 测试和脚本检查，其中包含 Xcode 方案未覆盖的网络测试。验证原生交互时，请在可见的 Mac 桌面上运行[验收脚本](../Tests/Tools/acceptance.py)，选择能覆盖改动的最小测试组或单个用例。

```sh
./Tests/Tools/acceptance.py
./Tests/Tools/acceptance.py notes --app dist/dev/BigBang.app
./Tests/Tools/acceptance.py input --app dist/dev/BigBang.app
```

第一条命令会构建应用并运行 `quick`。后两条通过 `--app` 复用已有构建，分别运行一组测试和单个用例。代码变更后，省略该参数即可重新构建。

| 测试组 | 用例 | 覆盖范围 |
| --- | --- | --- |
| `quick` | `reading` | 预设搜索、原文、标签、追问范围和重试后的结果恢复。不会写入剪贴板或请求模型 |
| `notes` | `transport`, `switch` | 通过本机回环服务验证两种 API 格式，以及对话分支、共享请求、切换预设、取消和错误处理 |
| `rendering` | `markdown`, `layout`, `streaming` | WebKit 渲染、图片、浅色和深色布局、滚动与选区 |
| `settings` | `localization`, `settings-input` | [语言切换](localization.zh-Hans.md)、输入法组字、快捷键、焦点、预设和剪贴板恢复 |
| `selection` | `search`, `shortcut`, `menu`, `notes-selection`, `input` | 外部应用、便签选区、安全输入框、剪贴板回退、编辑和重试 |

运行 `settings` 和 `selection` 时，请勿操作键盘和指针。`settings-input` 会临时使用系统剪贴板并注册快捷键。`selection` 使用独立的临时剪贴板，要求应用已签名，并获准使用辅助功能和发送输入事件。测试使用隔离的偏好设置和模拟凭据，禁止调用真实模型或改动登录项。

脚本会打印本次新建的输出目录，内含 `summary.json`、各用例的日志、报告和可用的截图。失败后可用脚本打印的命令单独重跑该用例。按 Ctrl-C 会等当前原生用例清理完毕再停止。`all` 运行四个详细测试组，它们已覆盖 `quick`。

## 代码导览

### 读取选区与自动提交

菜单、快捷键和搜索入口都通过 [PresetInvocation](../Sources/BigBang/PresetInvocation.swift) 按 UUID 查找预设。启用「直接输入」后，[AppDelegate](../Sources/BigBang/AppDelegate.swift) 会打开空白编辑器。读取选区时，便签不能激活应用或抢走来源控件的键盘焦点。即使前台是其他应用，当前选区也可能属于便签。

- [AXSelection](../Sources/BigBangSelection/AXSelection.swift) 检查焦点所在的控件。普通选区按 UTF-16 码元计数，WebKit 的文本标记可能不包含自动生成的列表编号。不同接口返回的选区互相冲突时，禁止模拟复制或自动提交。
- [SelectionCopyTransaction](../Sources/BigBangSelection/SelectionCopyTransaction.swift) 等待快捷键松开，再依次保存剪贴板的所有项目和格式。取消或退出时也要完成清理。剪贴板变更计数无法识别写入方，因此复制到的文本一律由用户核对。
- 异步读取密钥前后均须核对来源、发送目标、凭据版本和预设。焦点或选区变化时取消读取，发送目标或指令变化时保留草稿供核对。输入法组字期间禁止提交。

### 请求与结果

- [StickyModel](../Sources/BigBang/StickyWindow.swift) 保留原始输入，供查看、编辑和重试。在 [NoteInput](../Sources/BigBangCore/NoteInput.swift) 清理待发送的用户文本之前，先检查原文是否超过 100,000 个 UTF-8 字节。
- [FollowUpInput](../Sources/BigBangCore/FollowUpInput.swift) 保存当前分支的历史。只有通过校验且沿用原预设和指令的快照，才能提供助手消息。粘贴的 JSON 始终作为用户输入处理。
- [ModelRequest](../Sources/BigBangNetworking/ModelRequest.swift) 将指令与用户文本分开。[SSETransport](../Sources/BigBangNetworking/SSETransport.swift) 只允许保留 POST 方法的同源重定向。[ProtocolStreamDecoder](../Sources/BigBangNetworking/ProtocolStreamDecoder.swift) 要求明确的完成信号。仅遇到 EOF 或单独的 `[DONE]` 时，不能将部分回答判为成功。
- [NoteReading](../Sources/BigBang/NoteReading.swift) 管理标签和重试后的结果恢复。[ModelCache](../Sources/BigBangNetworking/ModelCache.swift) 管理请求复用。重试始终发起新请求。最后一个订阅者退出后才能取消共享流。

WebKit 通信接口和资源重建步骤见 [Markdown 渲染器](../tools/markdown/README.zh-Hans.md)。Swift 构建直接使用仓库中的资源。[图标生成工具](../tools/make-icon.swift) 为 `iconutil` 生成图标素材。

## 诊断

每次使用模拟文本，并为 `--report` 指定尚不存在的报告文件绝对路径。[LaunchMode](../Sources/BigBang/main.swift) 会拒绝同时指定多种模式或覆盖已有报告。

### 检查其他应用的选区

用以下参数启动已签名的应用，替换来源应用的进程 ID 和文件绝对路径。

```text
--selection-test --selection-fixture /absolute/path/expected.txt --target-pid PID --no-copy-fallback --report /absolute/path/report.json
```

等报告中的 `ready` 和 `trusted` 均为真后，切回来源文档，选中与样本完全一致的文本并按 ⌃⌥9。检查 `success`、`sourceStillCurrent` 和 `disposition`。此项诊断不会请求模型。省略 `--no-copy-fallback` 会允许临时复制，还可能记录样本的剪贴板元数据。

### 检查不同构建间的钥匙串访问

[签名检查脚本](../Tests/Tools/verify-keychain-continuity.sh) 使用模拟的钥匙串条目，需要 Developer ID 证书。将 `KEYCHAIN_CONTINUITY_REPORT_DIR` 设为新目录。

### 测试真实 API

此项[诊断](../Sources/BigBang/LiveAPIDiagnostic.swift)会读取钥匙串中保存的密钥并访问已配置的服务，运行前须**获得明确授权**。请使用经本应用 Developer ID 签名的 Release 构建。诊断会按每种 API 类型各发送一次固定的测试请求，报告记录状态和耗时，不含响应正文或凭据。

```sh
./scripts/app.py build --configuration release --sign developer-id
mkdir -p TestResults
report_dir=$(mktemp -d "$PWD/TestResults/live-api.XXXXXX")
open -n -W "$PWD/dist/dev/BigBang.app" --args --diagnose-live-api \
  --report "$report_dir/report.json"
```

## 共享工具

产品逻辑、翻译、测试和[应用配置](../macos-app.json)在本仓库维护。共享脚本、工作流和 `shared` 中列出的 Swift 辅助文件在 [macos-app-tooling 模板](https://github.com/mayflies-app/macos-app-tooling/tree/main/templates/macos-app#shared-maintenance)中修改。

在工具仓库根目录运行以下命令，将 `APP_CHECKOUT` 替换为本应用仓库的路径。同步会替换文件，请先检查工作区和暂存区的改动。同步后查看两个仓库的差异。

```sh
python3 -B scripts/sync_apps.py --check APP_CHECKOUT
python3 -B scripts/sync_apps.py --apply APP_CHECKOUT
```
