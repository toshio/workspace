# __PROJECT__

<!--
このファイルは Claude Code がこのプロジェクトで作業するときに毎回読み込む指示書です。
Claude に知っておいてほしいことを、短く具体的に書いてください（目安: 200 行以内）。
個人用のメモは CLAUDE.local.md に書きます（Git の管理外）。
-->

## 概要

<!-- このプロジェクトの目的を 1〜3 行で -->

## 構成

<!-- 主なディレクトリ・ファイルと役割 -->
- `scripts/` : 定期実行などで使うスクリプト
- `.container/crontab` : 定期実行の設定
- `.container/services.conf` : コンテナ起動時に常駐させるプログラムの設定
- `.container/web.json` : http://localhost:8000/ で公開する Web サービスの設定
- `.container/allowed_domains.txt` : このプロジェクトで使う外部ドメインの許可リスト（ホストで `squid-apply` を実行して反映）
- `.claude/` : このプロジェクト専用の Claude Code の設定（スキル、権限など）

## よく使うコマンド

<!-- 例:
- テスト: `uv run pytest`
- 実行: `uv run python -m app`
-->

## ルール

- Python のパッケージは `uv` で管理する（システムの Python に `pip install` しない）
- 秘密の値（API キーなど）はコードや CLAUDE.md に書かず、`.env` に置く（Git の管理外）
- 外部への通信は squid の許可リストにあるドメインだけ通る。403 になったら、勝手に回避しようとせず、ユーザーに `.container/allowed_domains.txt` への追加を相談する。追加はユーザーの了承を得てから行い、反映にはユーザーがホストで `squid-apply` を実行する必要があることを伝える
- 定期実行やサービスを追加・変更するときは `container-jobs` スキルの手順に従う
