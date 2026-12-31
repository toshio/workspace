---
name: container-jobs
description: このプロジェクトの定期実行 (cron)、常駐プログラム (サービス)、http://localhost:8000/ での Web 公開を追加・変更・確認する。「定期的に実行したい」「毎日○時に」「cron に登録」「起動時に立ち上げたい」「ブラウザで見られるようにしたい」「Web で公開したい」「サービスの状態やログを見たい」といった依頼のときに使う。
---

# 定期実行とサービスの管理

このコンテナでは、各プロジェクトの `.container/` にある設定が、コンテナ起動時と `workspace-sync` の実行時に登録される。
cron は workspace-cron (ホストのスリープで時刻がずれにくいコンテナ向けの cron)、常駐プログラムは supervisord が動かす。どちらも `node` ユーザーで実行され、root や `sudo` は使えない。

## 定期実行を追加・変更する

1. `.container/crontab` を編集する。書式は普通の crontab。
   - 時刻は日本時間 (`TZ=Asia/Tokyo`)
   - 作業ディレクトリはプロジェクト直下なので、パスはプロジェクトからの相対パスで書ける
   - 秒まで指定する 7 項目の書式も使える (`*/10 * * * * * *` = 10 秒ごと)
   - 前のジョブが終わっていないと、次の回は実行されない
   - ホストのスリープなどで予定時刻を過ぎた場合は、予定から 60 分以内なら再開直後に 1 回だけ実行される (それより古いものは実行されない)。ログに「遅れて実行」「実行しませんでした」と残る
   - 出力を残したいときは `>> logs/<name>.log 2>&1` のようにプロジェクト内へ書き出す (`logs/` は Git の管理外)
2. 書式を確認する: `workspace-cron -test .container/crontab`
3. 反映する: `workspace-sync`
   - 既存の crontab を書き換えた場合は自動で読み直されるが、`workspace-sync` を実行しても問題ない
4. 確認する: `supervisorctl status` で `cron-<プロジェクト名>` が RUNNING になっていること

複雑な処理は crontab に直接書かず、`scripts/` にスクリプトを作って呼び出す。

## 常駐プログラムを追加・変更する

1. `.container/services.conf` に supervisor の `[program:xxx]` セクションを書く。
   - プログラム名は全プロジェクトで重ならないよう、先頭にプロジェクト名を付ける (例: `[program:myproj-api]`)
   - `directory=%(here)s/..` でプロジェクト直下を作業ディレクトリにする (`%(here)s` は `.container/`)
   - ログは `stdout_logfile=/home/node/.local/state/workspace/logs/<プログラム名>.log` と `redirect_stderr=true` を指定する
2. 反映する: `workspace-sync`
   - `CANT_REREAD` などのエラーが出たら、表示されたファイルの書式を直してもう一度実行する
3. 確認する: `supervisorctl status`

## Web サービスを http://localhost:8000/ で公開する

ホストのブラウザから使う Web サービスは、web コンテナ (Caddy) を経由して `http://localhost:8000/<path>/` で公開する。Basic 認証が付く。

1. `.container/services.conf` でサービスを起動する。**`0.0.0.0` で待ち受けること** (`127.0.0.1` だと web コンテナから届かない)。
   - 例: `python -m http.server 8100 --bind 0.0.0.0` / Streamlit なら `--server.address 0.0.0.0`
   - ポート番号は他のプロジェクトと重ならないものにする
2. `.container/web.json` の `routes` に追加する:
   ```json
   {"routes": [{"path": "/myproj", "port": 8100, "strip_prefix": false}]}
   ```
   - `path` を省略すると `/<プロジェクト名>` になる
   - `strip_prefix: false` (既定) なら `/myproj/abc` がそのまま届くので、アプリ側でベースパスを `/myproj` に設定する (Streamlit なら `--server.baseUrlPath myproj`、FastAPI なら `root_path="/myproj"`)
   - アプリがベースパスに対応していない場合は `strip_prefix: true` にすると `/abc` として届く (ヘッダー `X-Forwarded-Prefix: /myproj` が付く)
3. 反映する: `workspace-sync` (出力に `web : /myproj/ -> app:8100` と出れば登録済み。web コンテナは数秒で読み込む)
4. 確認する: `curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8100/` でサービス自体が動いているか確かめる。ブラウザでの確認はユーザーに依頼する

Basic 認証のユーザーの追加・変更 (`web-passwd`) はユーザー自身が行う。Claude がパスワードを決めたり入力したりしない。

## 状態とログを確認する

- 一覧: `supervisorctl status`
- プロジェクトごとの状態 (有効・無効、公開パス): `workspace-ctl status`
- プロジェクトが `workspace-ctl disable` で無効になっていると、cron・サービス・Web 公開はすべて登録されない。有効に戻す (`workspace-ctl enable`) かどうかはユーザーに確認する
- ログ: `supervisorctl tail <プログラム名>` (追い続けるときは `tail -f`)
- ログファイル: `~/.local/state/workspace/logs/`

## 注意

- 外部への通信は squid の許可リストにあるドメインだけ通る。ジョブが 403 で失敗する場合は、このプロジェクトの `.container/allowed_domains.txt` への追加をユーザーに相談する
  - 追加するのはユーザーの了承を得てから。必要なドメインだけを書き、`.com` のような広すぎる指定はしない
  - 書いただけでは反映されない。ユーザーが git の差分を確認し、ホストで `.devcontainer/squid/squid-apply` を実行して反映する。Claude はこのコマンドを実行できない (ホスト用)
  - `/workspace/.devcontainer/squid/` のファイル (基本の許可リストや squid.conf) は編集しない。回避策 (別のプロキシや外部サービス経由で取得するなど) も取らない
- `supervisorctl stop` / `restart` / `shutdown` や、ほかのプロジェクトのプログラムの操作は、ユーザーに確認してから行う
- `.container/` に書いた内容は自動的に実行される。ユーザーの依頼にないジョブやサービスを追加しない
