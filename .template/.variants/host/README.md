# __PROJECT__

<!-- プロジェクトの説明 -->

ホスト（WSL の Ubuntu）で動かす Web アプリです。

## 必要なもの

- WSL（Ubuntu）
- Node.js 26 以上（`node --version` で確かめる）

## セットアップ

```sh
npm install
cp config.example.json config.json   # new-project で作った場合は作成済み
```

`config.json` の項目:

| 項目 | 内容 | 既定 |
| :--- | :--- | :--- |
| `title` | アプリの名前（画面と、http://localhost:8000/ の一覧に表示される） | `"__PROJECT__"` |
| `basePath` | すべての URL の先頭に付けるパス（`"/app"` なら `http://localhost:__PORT__/app/`） | `""`（付けない） |
| `server.host` | 待ち受けるアドレス | `"0.0.0.0"` |
| `server.port` | 待ち受けるポート | `__PORT__` |

http://localhost:8000/ の一覧には、`.container/web.json` の `title` と `url` で載ります。`server.port` や `basePath` を変えたら `url` も直し、開発用のコンテナで `workspace-sync` を実行してください。

## 起動

```sh
npm start
```

ブラウザー（Windows 側でもよい）で `http://localhost:__PORT__/` を開きます。止めるときは `Ctrl+C` です。

`server.host` が `0.0.0.0` のときは、ほかの PC からも接続できます。必要なら Windows 側（ファイアウォールなど）で遮ってください。

## サービスとして動かす（systemd）

ホストで実行します。

```sh
sed -e "s|@USER@|$(id -un)|g" -e "s|@DIR@|$PWD|g" -e "s|@NODE@|$(command -v node)|g" __PROJECT__.service \
  | sudo tee /etc/systemd/system/__PROJECT__.service
sudo systemctl daemon-reload
sudo systemctl enable --now __PROJECT__
```

ログは `journalctl -u __PROJECT__ -f`、再起動は `sudo systemctl restart __PROJECT__` です。

## ファイル構成

```
.
├── CLAUDE.md                 # Claude Code への指示書（毎回読み込まれる）
├── README.md
├── package.json
├── config.example.json       # 設定のひな形（config.json は Git の管理外）
├── __PROJECT__.service       # systemd のユニット
├── src/
│   └── main.ts               # サーバーの入口
├── .container/
│   └── web.json              # http://localhost:8000/ の一覧にリンクを載せる設定
├── .claude/
│   └── settings.json         # このプロジェクト用の Claude Code の設定
└── .vscode/
    └── extensions.json       # このプロジェクトで使う VS Code 拡張機能のおすすめ
```

開発用のコンテナについては `/workspace/README.md` を参照してください。
