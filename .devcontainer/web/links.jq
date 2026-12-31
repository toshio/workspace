# 各プロジェクトの .container/web.json の "links" (ホストで動くアプリへのリンク) を検査する jq フィルタ。
# app の workspace-sync (警告の表示) と web コンテナの web-init (一覧ページの生成) の両方で使う。
#
# 入力: [{"project": "<フォルダ名>", "config": {"links": [{"title": "...", "url": "..."}, ...]}}, ...]
# 出力: [{"project", "title", "url", "port", "error"}, ...]
#       リンク先は http(s)://localhost:<port>/... (または 127.0.0.1) に限る (外部のサイトへのリンクは作れない)

def url_re: "^https?://(localhost|127\\.0\\.0\\.1):(?<port>[0-9]{1,5})(?<path>(/[A-Za-z0-9._~%-]*)*)$";
# ブラウザ (Chrome・Firefox など) が安全のために接続を拒否するポート
def unsafe_port: IN(1, 7, 9, 11, 13, 15, 17, 19, 20, 21, 22, 23, 25, 37, 42, 43, 53, 69, 77, 79, 87, 95, 101, 102, 103, 104, 109, 110, 111, 113, 115, 117, 119, 123, 135, 137, 139, 143, 161, 179, 389, 427, 465, 512, 513, 514, 515, 526, 530, 531, 532, 540, 548, 554, 556, 563, 587, 601, 636, 989, 990, 993, 995, 1719, 1720, 1723, 2049, 3659, 4045, 4190, 5060, 5061, 6000, 6566, 6665, 6666, 6667, 6668, 6669, 6679, 6697, 10080);

[ .[]
  | .project as $p
  | ((.config.links // []) | if type == "array" then .[] else {error: "links は配列にしてください"} end)
  | (if type == "object" then . else {error: "links の形式が正しくありません ({\"title\": ..., \"url\": ...} にしてください)"} end) as $l
  | ($l.url | if type == "string" then (capture(url_re) // null) else null end) as $m
  | {project: $p,
     title: (($l.title // "") | tostring | if . == "" then $p else .[0:100] end),
     url: $l.url,
     port: (if $m then ($m.port | tonumber) else null end)}
  | .error = (
      if $l.error then $l.error
      elif $m == null then "url が正しくありません (http://localhost:<ポート>/ の形。パスは英数字と . _ ~ % - が使えます)"
      elif (.port < 1 or .port > 65535) then "url のポートが正しくありません (1〜65535)"
      elif (.port | unsafe_port) then "ポート \(.port) はブラウザが接続を拒否するポートです。別の番号にしてください"
      else null end)
  | if .error then .url = null else . end
]
