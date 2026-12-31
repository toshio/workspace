#!/usr/bin/env bash
# 定期実行用スクリプトのひな形。.container/crontab から呼び出す。
# cron から動くときは対話できないので、失敗したら終了コードで知らせる。
set -euo pipefail

# プロジェクト直下に移動する (どこから呼ばれても相対パスが使えるように)
cd "$(dirname "$0")/.."

echo "[$(date '+%Y-%m-%d %H:%M:%S')] example-job start"

# ここに処理を書く

echo "[$(date '+%Y-%m-%d %H:%M:%S')] example-job done"
