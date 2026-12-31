# __PROJECT__

<!--
このファイルは Claude Code がこのプロジェクトで作業するときに毎回読み込む指示書です。
Claude に知っておいてほしいことを、短く具体的に書いてください（目安: 200 行以内）。
個人用のメモは CLAUDE.local.md に書きます（Git の管理外）。
-->

## 概要

<!-- このプロジェクトの目的を 1〜3 行で -->

**このアプリはホスト（WSL の Ubuntu）で動かす Web アプリです。** 開発用のコンテナの中ではなく、ホストの systemd（`__PROJECT__.service`）で常駐します。

## 構成

<!-- 主なディレクトリ・ファイルと役割 -->
- `src/main.ts` : サーバーの入口（`npm start` / `node src/main.ts`）
- `config.json` : 設定（Git の管理外）。ひな形は `config.example.json`
- `__PROJECT__.service` : ホストで常駐させるための systemd のユニット
- `.container/web.json` : http://localhost:8000/ の一覧に、このアプリへのリンクを載せる設定（`title` と `url` を書く）
- `.claude/` : このプロジェクト専用の Claude Code の設定

## よく使うコマンド

- 起動: `npm start`
- テスト: `npm test`
- サービスの再起動（ホストで）: `sudo systemctl restart __PROJECT__`

## ルール

- `config.json` の `server.port` や `basePath` を変えたら、`.container/web.json` の `url` も合わせて直す（一覧のリンクは web.json の `url` だけを見る）
- `config.json` に項目を足したり変えたりしたら、`config.example.json` も合わせて直す（`config.json` は Git の管理外なので、ほかの PC ではひな形から作る）
- 秘密の値（パスワードのハッシュ、API キーなど）は `config.json` か `.env` に置き、コードや CLAUDE.md に書かない
- Claude が動いているのは開発用のコンテナの中で、ホストとは別の環境:
  - コードの編集と `npm test` はコンテナの中でできる
  - 本番のサーバー（ホストの systemd）の起動・停止・再起動はできない。必要なときはユーザーに `sudo systemctl restart __PROJECT__` を頼む
  - コンテナの中で `npm start` して `curl` で確かめるのはよいが、ブラウザからは見えない。終わったら止める
  - コンテナの中の外部への通信は squid の許可リストにあるドメインだけ通る（ホストで動くアプリ自体には、この制限はかからない）
- `config.json` に書かれたホストのパス（`/mnt/c/...` など）は、コンテナの中からは見えないことが多い。見えなくても、ホストでは正しいことがある
