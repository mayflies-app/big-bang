# 发布大爆炸

[English](releasing.md) · **简体中文**

[macos-app.json](../macos-app.json) 定义了应用包标识符 `app.mayfiles.BigBang`、仓库 `mayflies-app/big-bang` 和 Homebrew cask 名称 `bigbang`。版本号取自 [VERSION](../VERSION)。用 `--version` 指定版本不会改动该文件。

## 本地打包

```sh
./scripts/app.py package
./scripts/app.py release --dry-run
```

- `package` 在 `dist/release/universal/` 下生成采用临时签名的 Universal Release 包。检查 `app/BigBang.app`、DMG、JSON 元数据和 SHA-256 校验和。
- `release --dry-run` 仅预览发布计划，不会构建应用或连接 Apple、GitHub。

要使用 Developer ID 签名，请运行 `./scripts/app.py package --sign developer-id`。设置 `MACOS_SIGNING_IDENTITY` 和匹配的 `MACOS_TEAM_ID`，必要时指定 `CODE_SIGN_KEYCHAIN`。切换签名身份时，用 `--output` 指定不同的输出目录。本地打包不包含公证。

## 通过 GitHub Actions 发布

手动触发 [macOS release](../.github/workflows/release.yml) 前，核对源代码提交、稳定版本号和仓库。执行发布须先取得授权，并确保工作区干净。请单独审阅[双语版本说明](releases)，[发布脚本](../scripts/lib/release/release.py) 会自行生成简短的发布描述。

| `dry_run` | `publish` | 执行内容 |
| --- | --- | --- |
| `true`（默认） | 任意 | 预览计划，无需发布凭据。 |
| `false` | `false`（默认） | 用 Developer ID 为 Universal DMG 签名，提交给 Apple 公证，通过后将公证票据附加到 DMG。 |
| `false` | `true` | 继续将已验证的产物发布到 GitHub，并更新 [Homebrew tap](https://github.com/mayflies-app/homebrew-tap)。 |

设置 `publish=true` 时，仓库必须公开。如果已有匹配的公开版本，工作流会验证并复用其产物。分发前应核对源代码提交、签名、强化运行时（Hardened Runtime）、公证结果、票据和校验和。

### 仓库密钥

| 作业 | 所需密钥 |
| --- | --- |
| 打包 | `MACOS_CERTIFICATE`（证书和私钥一起导出后进行 Base64 编码）、`MACOS_CERTIFICATE_PASSWORD`、`MACOS_SIGNING_IDENTITY`、`MACOS_TEAM_ID` |
| 公证 | `MACOS_TEAM_ID`、`APPLE_NOTARIZATION_KEY_ID`、`APPLE_NOTARIZATION_ISSUER_ID`、`APPLE_NOTARIZATION_PRIVATE_KEY` |
| 更新 cask | 对 tap 仓库有写入权限的 `HOMEBREW_TAP_TOKEN` |

发布到 GitHub 使用工作流自带的令牌。注意区分 App Store Connect 的签发者 ID 和签名团队 ID。

## 重试失败的作业

保留工作流产物，选择 **Re-run failed jobs** 以复用已签名的原文件。重新构建可能导致公证检查点失效。

- **公证** — 用已保存的提交 ID 和匹配的 DMG 校验和恢复进度。如果找不到 ID，请在重新运行工作流前查看 Apple 的提交历史。
- **发布** — 重试时会验证草稿中的已有文件并补传缺失文件。如果文件内容不一致，先查明原因再继续。
- **Homebrew** — 更新 tap 失败时，已发布的版本仍然公开。用已验证的公开 DMG 重试 cask 作业。不要为修复 tap 而替换已发布的版本。

如果所需产物已过期，请重新运行工作流。详见共享工具的[重试步骤](https://github.com/mayflies-app/macos-app-tooling/blob/main/docs/releasing.md#retry-a-failed-job)和[发布故障排查](https://github.com/mayflies-app/macos-app-tooling/blob/main/docs/releasing.md#release-diagnostics)。
