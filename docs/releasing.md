# Releasing Big Bang

**English** · [简体中文](releasing.zh-Hans.md)

[macos-app.json](../macos-app.json) defines the bundle ID `app.mayfiles.BigBang`, repository `mayflies-app/big-bang` and Homebrew cask `bigbang`. [VERSION](../VERSION) supplies the version number. A `--version` override leaves the file unchanged.

## Local packaging

```sh
./scripts/app.py package
./scripts/app.py release --dry-run
```

- `package` builds an ad-hoc signed Universal Release package in `dist/release/universal/`. Inspect `app/BigBang.app`, the DMG, JSON metadata and SHA-256 checksum.
- `release --dry-run` previews the plan without building or contacting Apple or GitHub.

For Developer ID signing, use `./scripts/app.py package --sign developer-id`. Set `MACOS_SIGNING_IDENTITY` and the matching `MACOS_TEAM_ID`, plus `CODE_SIGN_KEYCHAIN` if needed. Use a separate `--output` directory when changing identities. Local packaging stops before notarization.

## GitHub Actions release

Before dispatching [macOS release](../.github/workflows/release.yml), verify the source commit, stable version and repository. Only execute an authorized release from a clean checkout. Review the [bilingual release notes](releases) separately. The [publish script](../scripts/lib/release/release.py) generates its own short description.

| `dry_run` | `publish` | Effect |
| --- | --- | --- |
| `true` (default) | Either | Preview the plan without release credentials. |
| `false` | `false` (default) | Sign the Universal DMG with Developer ID, submit it to Apple for notarization and staple the ticket. |
| `false` | `true` | Also publish verified assets on GitHub and update the [Homebrew tap](https://github.com/mayflies-app/homebrew-tap). |

With `publish=true`, the repository must be public. If a matching public release exists, the workflow verifies and reuses its assets. Before distribution, check the source commit, signature, Hardened Runtime, notarization, stapling and checksums.

### Repository secrets

| Job | Secrets |
| --- | --- |
| Package | `MACOS_CERTIFICATE` (Base64-encoded certificate and private key export), `MACOS_CERTIFICATE_PASSWORD`, `MACOS_SIGNING_IDENTITY`, `MACOS_TEAM_ID` |
| Notarize | `MACOS_TEAM_ID`, `APPLE_NOTARIZATION_KEY_ID`, `APPLE_NOTARIZATION_ISSUER_ID`, `APPLE_NOTARIZATION_PRIVATE_KEY` |
| Cask | `HOMEBREW_TAP_TOKEN` with write access to the tap |

Publication uses the workflow’s GitHub token. The App Store Connect issuer ID and the signing team ID are distinct.

## Retry a failed job

Keep workflow artifacts and choose **Re-run failed jobs** to preserve the signed bytes. Rebuilding can invalidate a notarization checkpoint.

- **Notarization** — Resume with the retained submission ID and matching DMG checksum. If the ID is missing, check Apple submission history before starting a new run.
- **Publication** — A retry verifies existing draft assets and uploads missing files. Investigate mismatched bytes before proceeding.
- **Homebrew** — A tap failure leaves the release public. Retry the cask job using the verified public DMG. Never replace the published version to repair the tap.

Expired inputs require a new run. See the shared [retry procedure](https://github.com/mayflies-app/macos-app-tooling/blob/main/docs/releasing.md#retry-a-failed-job) and [release diagnostics](https://github.com/mayflies-app/macos-app-tooling/blob/main/docs/releasing.md#release-diagnostics).
