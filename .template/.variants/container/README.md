# __PROJECT__

<!-- プロジェクトの説明 -->

## 使い方

<!-- セットアップと実行の手順 -->

## ファイル構成

```
.
├── CLAUDE.md                 # Claude Code への指示書（毎回読み込まれる）
├── .claude/
│   ├── settings.json         # このプロジェクト用の Claude Code の設定（権限など）
│   └── skills/
│       └── container-jobs/   # 定期実行・サービスを扱うためのスキル
├── .container/
│   ├── crontab               # 定期実行の設定
│   ├── services.conf         # 常駐プログラムの設定
│   ├── web.json              # http://localhost:8000/ で公開する設定
│   └── allowed_domains.txt   # このプロジェクトで使う外部ドメインの許可リスト
├── .vscode/
│   └── extensions.json       # このプロジェクトで使う VS Code 拡張機能のおすすめ
└── scripts/                  # 定期実行などで使うスクリプト
```

実行環境については `/workspace/README.md` を参照してください。
