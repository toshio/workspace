# 各プロジェクトの .container/web.json を検査し、公開するルートの一覧を作る jq フィルタ。
# app の workspace-sync (警告の表示) と web コンテナの web-init (Caddyfile の生成) の両方で使う。
#
# 入力: [{"project": "<フォルダ名>", "config": <web.json の中身>}, ...]
# 出力: [{"project", "path", "port", "strip_prefix", "error"}, ...]
#       error が null のものだけが公開される。転送先は常に app:<port> に固定される。

def path_ok: type == "string" and test("^(/[A-Za-z0-9._~-]+)+$");
def port_ok: type == "number" and . == floor and . >= 1 and . <= 65535;

[ .[]
  | .project as $p
  | (if (.config | type) == "object" and ((.config.routes // []) | type) == "array"
     then (.config.routes // [])[]
     else "invalid" end) as $r
  | if ($r | type) != "object" then
      {project: $p, path: null, port: null, strip_prefix: false,
       error: "web.json の形式が正しくありません ({\"routes\": [...]} の形にしてください)"}
    else
      {project: $p,
       path: ($r.path // ("/" + $p)),
       port: $r.port,
       strip_prefix: ($r.strip_prefix // false)}
      | .error = (
          if (.path | path_ok | not) then "path が正しくありません (例: /myapp。英数字と . _ ~ - が使えます)"
          elif .path == "/" then "path に / は使えません (一覧ページ用)"
          elif (.port | port_ok | not) then "port が正しくありません (1〜65535 の整数)"
          elif (.strip_prefix | type) != "boolean" then "strip_prefix は true か false にしてください"
          else null end)
    end
]
# 同じ path が複数あるときは、先に出てきたもの (プロジェクト名の順) だけを有効にする
| reduce .[] as $r ({seen: {}, out: []};
    if $r.error != null then .out += [$r]
    elif .seen[$r.path] != null then .out += [$r + {error: ("path が " + .seen[$r.path] + " と重複しています")}]
    else .seen[$r.path] = $r.project | .out += [$r]
    end)
| .out
