# WindowRec

ウインドウや範囲の映像と、アプリの音声を一緒に録る、軽量な画面録画ツールです。メニューバーに常駐し、ホットキーひとつで録画できます。

- **ウインドウ録画**：選んだウインドウの中身と、そのアプリの音だけを録る（重なった他のウインドウや通知、他アプリの音は入らない）
- **範囲録画**：ドラッグで選んだ範囲を録る
- **軽量モード**：共有向けに小さく録り、停止と同時にクリップボードへ入れる（SlackやDiscordにそのまま貼れる）
- **自動アップデート**：新しい版が出るとメニューに「更新」が出る

| OS | 状態 |
|---|---|
| macOS 13 以降（Apple Silicon / Intel） | 対応 |
| Windows 10 / 11 | [wcap を使う](#windows) |

## AI エージェント（Claude Code / Cursor / Codex 等）で入れる

普段お使いの AI に、次の1文をそのまま貼るだけで導入できます。

> `https://github.com/worldmap-game/WindowRec` を見て WindowRec をインストールして起動して

## 手動で入れる（macOS）

ターミナルに次の1行を貼って実行します。

```bash
curl -fsSL https://raw.githubusercontent.com/worldmap-game/WindowRec/main/install.sh | bash
```

`~/Applications/WindowRec.app` に入り、そのまま起動します。初回は「画面収録とシステムオーディオ録音」の許可を求められます。許可したら、メニューバーの ◉ から「WindowRecを再起動」を選んでください。

## 使い方（macOS）

| 操作 | 内容 |
|---|---|
| ⌃⌥⌘R | 最前面のウインドウを録画／停止 |
| ⌃⌥⌘A | 範囲を選んで録画／停止（Esc で取り消し） |
| メニューバーの ◉ | ウインドウを選んで録画、設定の切り替え |

- 保存先は `~/Movies/WindowRec/`。停止すると Finder でファイルを表示します。
- 形式は mp4（H.264 / AAC）。通常は実ピクセル・最大60fps、長辺3840pxまで。
- 「軽量」をオンにすると、長辺1280px・30fps・低ビットレートになります（1280×720 で1分あたり最大9MB前後）。
- 範囲録画の音声は Mac 全体の音になります。録画中の赤い点線の枠は動画には写りません。

## アップデート

新しい版が公開されると、メニューに「v1.2.3 に更新」が出ます。選ぶとダウンロードして入れ替え、起動し直します。
インストール時にこの Mac 専用の署名を付けるので、アップデートしても画面収録の許可は外れません。

## Windows

Windows では、同じ仕組み（ウインドウ単位の録画＋そのアプリの音声）を持つオープンソースの [wcap](https://github.com/mmozeiko/wcap) を使います。単体の exe で、インストールは不要です。

| 操作 | 内容 |
|---|---|
| Ctrl + Win + PrintScreen | アクティブなウインドウを録画／停止（そのアプリの音だけが入る） |
| Ctrl + Shift + PrintScreen | 範囲を選んで録画／停止 |
| Ctrl + PrintScreen | カーソルのあるモニターを録画／停止 |

共有向けに軽く録るには、トレイアイコンの設定で Max Width を 1280、Max Framerate を 30 にします。Windows 10 バージョン 1903 以降が必要です。ウイルス対策ソフトが誤検知することがあります。

## 開発

```
mac/                  macOS 版（Swift / ScreenCaptureKit / AVAssetWriter）
install.sh            インストーラ兼アップデータ
.github/workflows/    タグから自動でビルド・公開
```

- ローカルビルド：`mac/build.command` をダブルクリック、または `mac/build.sh`（Xcode か Command Line Tools が必要）
- リリース：`v1.2.3` のようなタグを push すると、GitHub Actions が arm64 + x86_64 のアプリをビルドして Releases に公開します

---

## For LLM / Coding Agents (Automated Install Guide)

When the user asks you to install, update, or run **WindowRec** on macOS:

- **Do NOT run `git clone`, `swiftc`, or `xcode-select --install`.** `install.sh` downloads a prebuilt Universal (`arm64` + `x86_64`) `WindowRec.app` from GitHub Releases using `/usr/bin/curl` and `/usr/bin/ditto`.
- Requires macOS 13 or later.

```bash
# Install or update to the latest release, then launch (a few seconds)
curl -fsSL https://raw.githubusercontent.com/worldmap-game/WindowRec/main/install.sh | bash
```

- Installs to `~/Applications/WindowRec.app`. Use `--no-open` to skip launching.
- The script signs the app with a per-Mac self-signed identity (`WindowRec Local Signing`, created in the login keychain on first install) so the Screen Recording permission survives updates. If macOS shows a keychain prompt, ask the user to choose "Always Allow".
- **First launch needs the user:** macOS asks for "Screen & System Audio Recording" permission. Ask the user to allow it in System Settings, then choose 「WindowRecを再起動」 from the menu bar icon. You cannot grant this permission for them.
- To update later, run the same command again, or the user can pick the update item in the app's menu.
- On Windows, do not run `install.sh`; point the user to the Windows section above.
