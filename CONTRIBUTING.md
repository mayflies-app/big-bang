# Contributing to Big Bang

**English** · [简体中文](CONTRIBUTING.zh-Hans.md)

## Report a problem

Include the Big Bang and macOS versions, Mac architecture, reproduction steps, expected result and actual result. For selection issues, name the source app and how you invoked the preset (shortcut, menu or search).

Use sample text and remove credentials from screenshots and logs. Report sensitive security issues privately to [nshcr](https://github.com/nshcr).

## Propose a change

Discuss substantial product changes before implementation. See [Development](docs/development.md) for setup, [Localization](docs/localization.md) for UI text and [Shared tooling](docs/development.md#shared-tooling) for scripts, workflows and shared Swift helpers.

| Change | What to check |
| --- | --- |
| Documentation | Check both languages, links, anchors and referenced paths. Run `git diff --check`. |
| Code | Reproduce the issue, add regression coverage where needed and run `./scripts/app.py test`. |
| Native interactions | Run the [affected desktop checks](docs/development.md#product-checks) and keep fresh reports or screenshots. |
| Packaging | Check the affected [local package or release plan](docs/releasing.md#local-packaging). |

Update each English guide and its `.zh-Hans.md` companion together. Match the steps, commands and limits, use the actual UI labels and link to pages in the reader’s language. [Release notes](docs/releases) keep both languages in one file per version.

Summarize the user-visible change and the checks you ran. Leave test output, credentials and signing files out of commits. Contributions use the [MIT license](LICENSE). Preserve copyright attribution.
