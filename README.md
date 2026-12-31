# Claude Execution Environment

Claude Code を **外部への通信を許可リストで制限したコンテナ内** で動かすための Dev Container 環境です。

## 設計思想

| 方針 | 実現方法 |
|---|---|
| Claude が触れる範囲をコンテナ内に閉じる | ホストの本リポジトリだけを `/workspace` にマウントし、その他のホストのファイルは見せない |
| 外部通信は許可したドメインだけ | `app` コンテナは外部に出られない内部ネットワーク (`proxy_net`, `internal: true`) にだけ接続し、外へ出る経路は squid プロキシのみ。squid の許可リスト (`squid.conf` / `allowed_domains.txt`) に載っていない宛先は 403 で拒否される |
| root で動かさない | node イメージ標準の `node` ユーザー (UID/GID 1000) で実行し、`sudo` も入れていない |
| 再ビルドしてもログイン状態を残す | `CLAUDE_CONFIG_DIR=/home/node/.claude` で設定ファイル (`.claude.json` を含む) をすべて `~/.claude` に置き、名前付きボリューム `claude-code-config` に保存する |
| 通信は記録して後から確認する | squid の `access.log` で、許可・拒否されたアクセスを全部確認できる |
| 定期実行と常駐プロセスはプロジェクトごとに持たせる | 各プロジェクトの `.container/` に crontab とサービス設定を置き、コンテナ起動時に自動で登録する。全体の管理は supervisord、cron はホストのスリープで時刻がずれにくい workspace-cron が担当 |
| Web の入口は1つにまとめ、認証を付ける | 各プロジェクトの Web サービスは、`web` コンテナ（Caddy）の `http://localhost:8000/<パス>/` にまとめて公開する。この PC からだけ接続でき、Basic 認証が必要。転送先は `app` のサービスだけに限る |

### 全体構成

この環境は、`app`、`squid`、`web` の3つのコンテナでできています。Claude Code は `app` の中で動き、外部への通信はすべて `squid` を通ります。ホストのブラウザから `app` のサービスを使うときは、`web` を通ります。

```mermaid
flowchart LR
    subgraph HOST["ホスト（Windows / WSL2 など）"]
        VSC["VS Code<br>Dev Containers"]
        BR["ブラウザ<br>localhost:8000"]
        REPO[("このリポジトリ<br>と各プロジェクト")]
        subgraph DOCKER["Docker"]
            APP["app コンテナ<br>node ユーザー<br>Claude Code / supervisord"]
            SQUID["squid コンテナ<br>許可リストで通信を判定"]
            WEB["web コンテナ<br>Caddy / Basic 認証"]
            VOL[("ボリューム<br>claude-code-config")]
        end
    end
    NET(("インターネット"))

    VSC -- "接続" --> APP
    REPO -- "/workspace にマウント" --> APP
    VOL -- "~/.claude にマウント" --> APP
    APP -- "proxy_net<br>HTTP(S)_PROXY=squid:3128" --> SQUID
    SQUID -- "egress_net<br>許可したドメインのみ" --> NET
    BR -- "127.0.0.1:8000" --> WEB
    WEB -- "proxy_net<br>app:ポート へ転送" --> APP
```

| 要素 | 役割 |
|---|---|
| `app` コンテナ | Claude Code、各種ツール、定期実行やサービスが動く作業場所。`node` ユーザーで動く |
| `squid` コンテナ | 外部へ出る唯一の出口。許可リストにあるドメインへの通信だけを中継する |
| `web` コンテナ | ホストのブラウザからの入口。`http://localhost:8000/<パス>/` を `app` の各サービスに振り分ける |
| `/workspace` | ホストのこのリポジトリのフォルダ。各プロジェクトもここに置く |
| ボリューム `claude-code-config` | Claude Code のログイン情報・設定・会話の記録。再ビルドしても残る |

### proxy_net による通信制限

`proxy_net` は、`docker-compose.yml` で `internal: true` を指定した Docker の内部ネットワークです。

- **外部への経路がない:** 内部ネットワークにはインターネットへの出口がありません。このネットワークにつながったコンテナどうしは通信できますが、外部には出られません
- **app がつながっているのは proxy_net だけ:** `app` コンテナは外部に直接出る手段を持っていません
- **squid は2つのネットワークにつながる:** `squid` は `proxy_net` と、外部に出られる通常のネットワーク `egress_net` の両方につながっています。そのため `squid` が、`app` から外部への唯一の出口になります
- **web も2つのネットワークにつながる:** `web` は `proxy_net` と、ホストにポートを公開するための `ingress_net` につながっています。`web` は決められた `app:<ポート>` にしか転送しないので、`app` から `web` を経由して外部に出ることはできません

```mermaid
flowchart LR
    APP["app コンテナ"]
    PN{{"proxy_net<br>internal: true<br>外部への経路なし"}}
    SQUID["squid コンテナ<br>外部への出口"]
    EN{{"egress_net<br>通常のネットワーク"}}
    NET(("インターネット"))
    WEB["web コンテナ<br>ホストからの入口"]
    IN{{"ingress_net<br>ポート公開用"}}
    HOSTP["ホストの<br>127.0.0.1:8000"]

    APP --- PN
    PN --- SQUID
    SQUID --- EN
    EN --- NET
    PN --- WEB
    WEB --- IN
    IN --- HOSTP
    APP -- "直接は出られない" --x NET
```

`app` はポートを公開していません。そのため、`app` のサービスにホストや LAN から直接つながることはなく、必ず `web` の Basic 認証を通ります。

`app` 内のプログラムは、環境変数 `HTTP_PROXY` / `HTTPS_PROXY` に従って `squid` に接続を頼みます。`squid` は宛先を許可リストと照らし合わせ、許可されたドメインだけを中継します。

```mermaid
sequenceDiagram
    participant C as app（Claude / スクリプト）
    participant S as squid
    participant A as 許可したドメイン<br>（例: api.anthropic.com）
    participant X as 許可していないドメイン<br>（例: example.com）

    C->>S: api.anthropic.com:443 につないで
    S->>S: 許可リストを確認 → 許可
    S->>A: 接続を中継
    A-->>C: 応答（squid 経由）

    C->>S: example.com:443 につないで
    S->>S: 許可リストを確認 → 拒否
    S-->>C: 403（access.log に TCP_DENIED と記録）

    Note over C,X: プロキシを使わずに直接つなごうとしても、<br>proxy_net には外部への経路がないので失敗する
```

この仕組みでは、プログラムがプロキシの設定を無視しても、外部には出られません。squid が止まったときも同じで、通信がすべて止まるだけです。制限が外れて何でも通るようにはなりません。

### ビルド時と実行時の違い

ネットワークを制限しているのは、`app` コンテナが実行されている間だけです。

```mermaid
flowchart TB
    subgraph BUILD["ビルド時（docker build / Rebuild Container）"]
        B1["Dockerfile の apt-get / npm install / curl"] --> B2["通常の Docker ネットワーク<br>制限なし"]
    end
    subgraph RUN["実行時（コンテナが動いている間）"]
        R1["Claude Code / cron / サービス / ターミナル"] --> R2["squid 経由のみ<br>許可リストで制限"]
    end
```

ツールを追加するときは、実行時にインストールするより Dockerfile に書くほうが確実です。実行時だと、許可リストにないドメインからは取得できないためです。

### 再ビルドしても残るもの

```mermaid
flowchart LR
    subgraph KEEP["再ビルドしても残る"]
        W["/workspace<br>ホストのフォルダ<br>各プロジェクト・.devcontainer"]
        V["~/.claude<br>ボリューム claude-code-config<br>ログイン情報・設定・会話の記録・スキル"]
    end
    subgraph LOST["再ビルドで作り直される"]
        I["イメージ内のファイル<br>ツール・/usr/local/bin のスクリプト"]
        L["~/.local/state/workspace<br>supervisord と cron のログ"]
        T["/tmp<br>作業用の一時ファイル"]
    end
```

残したいログやデータは、各プロジェクトのフォルダ（`/workspace/<project>/` 以下）に書き出してください。

### コンテナ内のプロセス構成

コンテナが起動すると、各プロジェクトの `.container/` を読み込んでから supervisord が起動し、定期実行とサービスを管理します。

```mermaid
flowchart TB
    TINI["tini（PID 1）<br>シグナルの転送と終了したプロセスの回収"]
    INIT["container-init"]
    SYNC["workspace-sync --no-reload"]
    PROJ[("/workspace/*/.container/<br>crontab / services.conf")]
    DIS[("/workspace/.disabled-projects<br>無効にしたプロジェクト")]
    CONFD[("~/.local/state/workspace/conf.d/<br>cron-プロジェクト名.conf<br>svc-プロジェクト名.conf")]
    SUP["supervisord"]
    CRON["cron-プロジェクト名<br>workspace-cron"]
    SVC["services.conf の program<br>例: project-a-api"]
    JOB["ジョブ"]

    TINI --> INIT
    INIT -- "1. 設定を集める" --> SYNC
    SYNC -. "読む" .-> PROJ
    SYNC -. "無効のものは飛ばす" .-> DIS
    SYNC -- "生成" --> CONFD
    INIT -- "2. 起動" --> SUP
    SUP -. "読む" .-> CONFD
    SUP --> CRON
    SUP --> SVC
    CRON -- "指定の時刻に実行" --> JOB
```

- 止まったプログラムは、supervisord が自動で再起動します
- supervisord が設定の誤りで止まっても、`container-init` はコンテナを動かし続けます
- Claude Code や VS Code のターミナルは、これとは別に、VS Code からの接続として動きます

## ディレクトリ構成

```
.
├── .devcontainer/
│   ├── devcontainer.json    # VS Code Dev Container の設定（ユーザー、拡張機能）
│   ├── docker-compose.yml   # app / squid / web の3コンテナ、ネットワーク、環境変数（プロキシなど）の定義
│   ├── claude.env.example   # 秘密の環境変数のひな形（claude.env にコピーして使う。claude.env は Git の管理外）
│   ├── Dockerfile           # app イメージ（node:26-trixie-slim ベース。Node.js 26 + Python3 + Claude Code）
│   ├── runner/
│   │   ├── container-init       # app コンテナのメインプロセス。workspace-sync の後に supervisord を起動
│   │   ├── workspace-sync       # 各プロジェクトの .container/ を集めて supervisord に反映
│   │   ├── workspace-ctl        # プロジェクトごとに cron・サービス・Web 公開を有効/無効にする
│   │   ├── new-project          # .template から新しいプロジェクトを作る
│   │   ├── web-passwd           # web の Basic 認証のユーザーを管理する
│   │   └── supervisord.conf     # supervisord 全体の設定
│   ├── squid/
│   │   ├── Dockerfile           # squid イメージ（ubuntu/squid:latest + 追加リストの初期ファイル）
│   │   ├── squid.conf           # プロキシ設定と基盤用の許可リスト（Claude / パッケージ）
│   │   ├── allowed_domains.txt  # 全員に共通の許可リスト（ドキュメント・データ収集など）
│   │   └── squid-apply          # 【ホストで実行】各プロジェクトの許可リストを squid に反映する
│   └── web/
│       ├── Dockerfile           # web イメージ（caddy:2 + jq）
│       ├── web-init             # web コンテナのメインプロセス。設定を検査して Caddyfile を作る
│       ├── routes.jq            # web.json の routes の検査ルール（app と web で共通）
│       ├── links.jq             # web.json の links（ホストのアプリへのリンク）の検査ルール（app と web で共通）
│       └── state/               # app と web で共有するルート一覧と認証ユーザー（中身は Git の管理外）
├── .gitignore               # /workspace 直下のプロジェクト（別リポジトリ）を無視する
├── claude.code-workspace.example  # VS Code のワークスペース設定のひな形（このリポジトリで管理）
├── claude.code-workspace    # 各自の手元用（.example からコピーして自由に編集。Git の管理外）
├── README.md
├── .template/               # 新しいプロジェクトのひな形（このリポジトリで管理。ls では表示されない）
│   ├── .claude/ .vscode/    #   共通のファイル
│   └── .variants/
│       ├── container/       #   コンテナで動くプロジェクト用（new-project <名前>）
│       └── host/            #   ホストで動く Web アプリ用（new-project --host <名前>）
└── <project>/               # 各プロジェクト（別リポジトリ。new-project で作るか clone する）
    ├── CLAUDE.md            # 任意。このプロジェクト用の Claude への指示書
    ├── .claude/             # 任意。このプロジェクト用のスキル・設定
    └── .container/          # 任意。置くと自動で登録される
        ├── crontab
        ├── services.conf
        ├── web.json
        └── allowed_domains.txt
```

`/workspace` 直下のプロジェクトは、それぞれ別のリポジトリとして管理します。この環境のリポジトリでは `.gitignore` で無視しています。この環境自体にファイルを追加したときは、`.gitignore` に `!/<ファイル名>` を追記してください。

名前が `.` で始まるフォルダ（`.template` など）は、定期実行とサービスの自動登録の対象になりません。

## 前提

- Docker（Docker Desktop / WSL2 上の Docker Engine など）
- VS Code と拡張機能「Dev Containers」(`ms-vscode-remote.remote-containers`)
- Claude のアカウント（Pro / Max / Team など）または Anthropic の API キー

## 使い方

### 1. コンテナを起動する

1. VS Code で本リポジトリのフォルダを開く
2. コマンドパレット (`Ctrl+Shift+P`) から **Dev Containers: Reopen in Container** を実行する
3. 初回はイメージのビルドが行われる。終わると `postCreateCommand` が各ツールのバージョンを表示する

### VS Code のワークスペース設定（任意）

複数のプロジェクトを VS Code のサイドバーに並べたいときは、ワークスペースファイルを使います。初回だけ、ひな形をコピーしてください。

```
cp claude.code-workspace.example claude.code-workspace
```

`claude.code-workspace` は各自の手元用のファイルで、Git の管理外です。プロジェクトのフォルダを追加するなど、自由に編集してかまいません。`git pull` で上書きされることもありません。

```json
{
  "folders": [
    { "path": "." },
    { "path": "my-project" }
  ],
  "settings": {}
}
```

全員に共通で入れたい変更は、`claude.code-workspace.example` のほうを編集してコミットします。

### コンテナに入っているツール

| 種類 | ツール |
|---|---|
| 言語・実行環境 | Node.js 26 (公式イメージ), Python 3.13 (`venv` / `pip`), `uv` |
| 開発ツール | `git`, `gh` (GitHub CLI), `claude`, `rg`（Claude Code に同梱） |
| 定期実行・常駐 | `supervisord` / `supervisorctl`, `workspace-cron`, `workspace-sync`, `workspace-ctl`（プロジェクトの有効・無効） |
| プロジェクト作成 | `new-project`（コンテナで動くプロジェクト）、`new-project --host`（ホストで動く Web アプリ） |
| Web インタフェース | `web-passwd`（Basic 認証のユーザー管理） |
| ユーティリティ | `curl`, `jq`, `less`, `vim`, `procps` (`ps` / `top`), `zip` / `unzip` |
| ロケール | `TZ=Asia/Tokyo`, `LANG=C.UTF-8` |

ほかのツールが必要になったら Dockerfile に追加して、**Dev Containers: Rebuild Container** を実行します。

### 2. Claude Code を起動する

コンテナ内のターミナルで実行します。

```
$ claude
```

初回はログインが必要です。表示される URL をホストのブラウザで開いて認証します。VS Code のサイドバーにある Claude Code 拡張機能からも同じように使えます。

ログインの方法と、長期トークン（`CLAUDE_CODE_OAUTH_TOKEN`）を使う方法は、次の「認証」で説明します。

## 認証

この環境では、次の2つの方法を使えます。**通常は A（ログイン）で十分です。**

| | A. `claude` コマンドでログイン（標準） | B. 長期トークン `CLAUDE_CODE_OAUTH_TOKEN` |
|---|---|---|
| 準備 | `claude` を起動してブラウザで認証する | `claude setup-token` で発行し、`.devcontainer/claude.env` に書く |
| 認証情報の保存先 | ボリューム内の `~/.claude/.credentials.json` | 環境変数（`claude.env` から渡す） |
| 再ビルド後 | 引き継がれる | 引き継がれる |
| 向いている使い方 | 普段の対話的な利用 | 複数の環境で同じ認証を使う、ログインし直さずに長期間動かしたい定期実行など |
| 必要な契約 | Claude のサブスクリプション（Pro / Max など）または Console アカウント | Pro / Max / Ultra / Team / Enterprise のいずれかのプラン |
| 使える機能 | すべて | モデルへのリクエストのみ（Remote Control、claude.ai のコネクタは使えない） |

A でログインしておけば、`.container/crontab` から実行する `claude -p "..."` も同じ認証情報を使います。定期実行のためだけに B が必要になるわけではありません。

```mermaid
flowchart LR
    subgraph A["A. ログイン（標準）"]
        A1["claude を起動<br>または claude auth login"] --> A2["ブラウザで認証"] --> A3[("~/.claude/.credentials.json<br>ボリュームに保存")]
    end
    subgraph B["B. 長期トークン"]
        B1["claude setup-token"] --> B2["表示されたトークンを<br>.devcontainer/claude.env に書く"] --> B3["Rebuild Container"] --> B4[("環境変数<br>CLAUDE_CODE_OAUTH_TOKEN")]
    end
    A3 --> CC["Claude Code<br>対話・claude -p・cron"]
    B4 -- "設定していれば優先" --> CC
```

### A. ログインする（標準）

```
$ claude          # 初回起動時にログイン画面が出る
> /login          # ログインし直す・アカウントを切り替える
```

コマンドラインからも操作できます。

```
claude auth login     # ログイン
claude auth status    # 状態の確認
claude auth logout    # ログアウト
```

### B. 長期トークンを使う

#### 1. トークンを発行する

`claude` コマンドが使える環境で実行します。このコンテナ内でも、ホストでもかまいません。

```
claude setup-token
```

表示される URL をブラウザで開いて認証すると、`sk-ant-oat01-...` で始まるトークンが表示されます。

- トークンは**表示されるだけで、どこにも保存されません。** その場で控えてください
- 有効期限は発行から1年です。期限が切れたら同じ手順で発行し直し、`claude.env` を書き換えて Rebuild Container を実行します
- Pro / Max / Ultra / Team / Enterprise のいずれかのプランが必要です
- このトークンでできるのはモデルへのリクエストだけです。Remote Control と claude.ai のコネクタ（claude.ai 側で追加した MCP など）は使えません。ローカルに設定した MCP サーバーは使えます
- `claude --bare` で起動した場合は、このトークンは読み込まれません（`ANTHROPIC_API_KEY` か `apiKeyHelper` が必要）

#### 2. コンテナに設定する

ひな形をコピーして、トークンを書き込みます。

```
cp .devcontainer/claude.env.example .devcontainer/claude.env
```

```
# .devcontainer/claude.env
CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-xxxxxxxx...
```

- **`claude.env` は `.gitignore` で Git の管理外にしてあります。** コミットしないでください
- `docker-compose.yml` の `env_file` から読み込みます。ファイルがなければ何もしないので、A だけで使う人は作る必要はありません
- 値は引用符で囲まないでください

#### 3. 反映して確認する

環境変数はコンテナを作るときに読み込まれるので、VS Code で **Dev Containers: Rebuild Container** を実行します。その後、コンテナ内で確認します。

```
env | grep -c CLAUDE_CODE_OAUTH_TOKEN   # 1 と表示されれば設定されている（値は表示しない）
claude auth status
```

#### トークンをやめる・入れ替える

`claude.env` の行を削除するか、値を書き換えてから、Rebuild Container を実行します。削除した場合は A のログイン情報が使われます。

### 両方を設定した場合

環境変数 `CLAUDE_CODE_OAUTH_TOKEN` は、`claude` コマンドでのログイン情報より**優先**されます。この環境でよく使う範囲では、次の順に判定されます。

```mermaid
flowchart TB
    S["claude を起動"] --> Q1{"ANTHROPIC_AUTH_TOKEN か<br>ANTHROPIC_API_KEY がある？"}
    Q1 -- "ある" --> R1["その API キーを使う"]
    Q1 -- "ない" --> Q2{"CLAUDE_CODE_OAUTH_TOKEN<br>がある？"}
    Q2 -- "ある" --> R2["長期トークンを使う"]
    Q2 -- "ない" --> Q3{"ログイン済み？<br>~/.claude/.credentials.json"}
    Q3 -- "はい" --> R3["ログインの認証情報を使う"]
    Q3 -- "いいえ" --> R4["ログイン画面を表示"]
```

公式ドキュメントでの優先順位（上ほど優先）は、すべて書くと次のとおりです。

1. クラウドプロバイダーの認証情報（`CLAUDE_CODE_USE_BEDROCK` / `CLAUDE_CODE_USE_VERTEX` / `CLAUDE_CODE_USE_FOUNDRY` を設定した場合）
2. `ANTHROPIC_AUTH_TOKEN`
3. `ANTHROPIC_API_KEY`
4. `apiKeyHelper` スクリプトの出力
5. `CLAUDE_CODE_OAUTH_TOKEN`
6. Anthropic のプロファイルやフェデレーションの認証情報
7. `/login`（`claude` コマンドでのログイン）の認証情報

- トークンを設定した状態で `/login` を実行すると、そのセッションだけはログインした認証に切り替わります
- どの認証が使われているかは、`claude auth status` か、`claude` 内の `/status` で確認できます

参考: [Claude Code の認証に関する公式ドキュメント](https://code.claude.com/docs/en/authentication)

### トークンの扱いについての注意

- 環境変数は、コンテナ内のすべてのプロセスから読めます。Claude 自身や、`.container/` から動くジョブも読めます。ホスト側では `docker inspect` でも見えます
- 2026年11月時点の公式ドキュメントには、発行したトークンを個別に無効化する方法は書かれていません（`/logout` は `/login` の認証情報だけが対象です）。トークンはパスワードと同じように扱い、`claude.env` 以外の場所に貼り付けないでください。漏れた疑いがあるときは、`claude.env` から削除したうえで、claude.ai のアカウント設定やサポートで対処方法を確認してください

## 新しいプロジェクトを作る

`.template` をひな形にして、`new-project` コマンドで作ります。プロジェクトの種類は2つあり、1つのテンプレートの中で使い分けます。

| 種類 | コマンド | 動く場所 | 例 |
|---|---|---|---|
| コンテナで動くプロジェクト | `new-project <名前>` | app コンテナ（cron・サービス・`http://localhost:8000/<パス>/` で公開） | herald |
| ホストで動く Web アプリ | `new-project --host [--port <番号>] <名前>` | ホスト（WSL）の systemd。一覧ページにリンクを載せる | filemanager、diary、manuscript |

```
new-project my-project              # コンテナで動くプロジェクト
new-project --host my-app           # ホストで動く Web アプリ（ポートは自動で選ぶ）
new-project --host --port 4500 my-app
cd /workspace/my-project
claude
```

`new-project` は次のことを行います。

- `.template` の共通のファイルに、種類ごとのファイル（`.template/.variants/container/` か `.template/.variants/host/`）を重ねて、`/workspace/<プロジェクト名>` にコピーする
- ファイルの中身と名前の `__PROJECT__` をプロジェクト名に、`__PORT__` をポートに置き換える
- コンテナで動くプロジェクトなら `logs/` を作る。ホストで動く Web アプリなら `config.example.json` から `config.json` を作る
- `git init` する（コミットはしない）

`--host` でポートを省略すると、ほかのプロジェクトが使っていない番号を 2000、3000、4000… の順に選びます。web コンテナの 8000 番と、ブラウザが接続を拒否する番号（6000 など）は選びません。

```mermaid
flowchart LR
    T[("/workspace/.template")] -- "new-project my-project" --> C["共通 + container"]
    T -- "new-project --host my-app" --> H["共通 + host"]
    C --> R["__PROJECT__ / __PORT__ を置き換え<br>git init"]
    H --> R
    R --> P[("/workspace/<名前>")]
    P -- "cd して claude を起動" --> CL["プロジェクト専用の<br>CLAUDE.md / スキル / 設定で作業"]
    P -- "workspace-sync" --> J["定期実行・サービス・Web 公開<br>または一覧へのリンクを登録"]
```

プロジェクト名に使えるのは、英数字と `.` `_` `-` です（先頭は英数字）。既存のリポジトリを使う場合は、`/workspace` 直下に clone し、必要なファイルを `.template` からコピーしてください。

### テンプレートの中身

共通（`.template/` の直下。どちらの種類にも入る）:

| ファイル | 役割 |
|---|---|
| `.claude/settings.json` | このプロジェクト用の Claude Code の設定。許可するコマンド（`supervisorctl status` など）と、読ませないファイル（`.env`）を指定してある |
| `.vscode/extensions.json` | このプロジェクトで使う VS Code 拡張機能のおすすめ。最初は空で、例をコメントで書いてある |

コンテナで動くプロジェクト（`.template/.variants/container/`）:

| ファイル | 役割 |
|---|---|
| `CLAUDE.md` | Claude がこのプロジェクトで毎回読み込む指示書。概要・構成・よく使うコマンド・ルールを書く |
| `.claude/skills/container-jobs/SKILL.md` | 定期実行とサービスを追加・確認するときの手順を Claude に教えるスキル |
| `.container/crontab` | 定期実行の設定。例はコメントにしてあるので、そのままでは何も実行しない |
| `.container/services.conf` | 常駐プログラムの設定。例はコメントにしてあるので、そのままでは何も起動しない |
| `.container/web.json` | `http://localhost:8000/` で公開する設定。`routes` は空なので、そのままでは何も公開しない |
| `.container/allowed_domains.txt` | このプロジェクトで使う外部ドメインの許可リスト。例はコメントにしてあるので、そのままでは何も許可しない。ホストで `squid-apply` を実行して反映する |
| `scripts/example-job.sh` | 定期実行用スクリプトのひな形 |
| `.gitignore` | `.env`、`CLAUDE.local.md`、`.claude/settings.local.json`、`logs/`、`.venv/` などを Git の管理外にする |
| `README.md` | プロジェクトの説明のひな形 |

ホストで動く Web アプリ（`.template/.variants/host/`）:

| ファイル | 役割 |
|---|---|
| `CLAUDE.md` | 指示書。「ホストで動くアプリで、サーバーの再起動はユーザーに頼む」「ポートを変えたら web.json の `url` も直す」などのルール入り |
| `config.example.json` | 設定のひな形（`title`・`basePath`・`server.host`・`server.port`）。`config.json` は Git の管理外 |
| `src/main.ts` | 最小限のサーバー。`config.json` の4項目を使って起動する |
| `package.json` | `npm start` / `npm test` |
| `<名前>.service` | ホストで常駐させるための systemd のユニット |
| `.container/web.json` | 一覧ページにリンクを載せる設定（`title` と `url`。ポートは作成時のもの） |
| `.gitignore` | `config.json`、`node_modules/`、`CLAUDE.local.md` などを Git の管理外にする |
| `README.md` | セットアップ・起動・systemd への登録の手順 |

### VS Code 拡張機能の分け方

| 置き場所 | 入れるもの | 動き |
|---|---|---|
| `.devcontainer/devcontainer.json` | 全プロジェクトで使うもの（今は `anthropic.claude-code` だけ） | コンテナを作るときに自動でインストールされる |
| 各プロジェクトの `.vscode/extensions.json` | そのプロジェクトだけで使うもの（Python なら `ms-python.python` など） | そのプロジェクトのフォルダを開いたときに、おすすめとして表示される |

いろいろなプロジェクトが並ぶ環境なので、共通の拡張機能は最小限にし、言語ごとの拡張機能は各プロジェクトに持たせています。

- **TypeScript / JavaScript:** 補完やエラー表示は VS Code に最初から入っているので、拡張機能は要りません
- **Python:** 自分でコードを書いたり読んだりする、または Claude にエラーや警告を拾わせたい場合は、`ms-python.python` を入れると便利です（関連する拡張機能を含めて約 300MB）。VS Code の Claude Code 拡張機能は VS Code が出すエラーや警告を Claude に渡せるので、Claude も型の誤りなどに気づきやすくなります

テンプレート自体を直すと、それ以降に作るプロジェクトに反映されます。すでに作ったプロジェクトは変わりません。

### プロジェクトごとの Claude の設定

各プロジェクトの `.claude/` に、そのプロジェクト専用の設定を置けます。

| 置き場所 | 内容 |
|---|---|
| `CLAUDE.md`（または `.claude/CLAUDE.md`） | 指示書。チームで共有する内容 |
| `CLAUDE.local.md` | 個人用の指示書（Git の管理外） |
| `.claude/rules/*.md` | 指示書を分割したもの。`paths:` を書くと、該当するファイルを扱うときだけ読み込まれる |
| `.claude/skills/<名前>/SKILL.md` | スキル。`/<名前>` で呼び出せるほか、Claude が必要に応じて使う |
| `.claude/agents/<名前>.md` | サブエージェント |
| `.claude/settings.json` | 権限などの設定（共有） |
| `.claude/settings.local.json` | 個人用の設定（Git の管理外） |
| `.mcp.json` | このプロジェクトで使う MCP サーバー |

すべてのプロジェクトで使いたいスキルや設定は、`~/.claude/skills/` や `~/.claude/settings.json` に置きます。`~/.claude` はボリュームなので、再ビルドしても残ります。

スキルの最小の書き方は次のとおりです。

```markdown
---
name: my-skill
description: 何をするスキルか、どういう依頼のときに使うか（重要な用途を先に書く）
---

ここに手順や知識を書く（500 行以内が目安）。補足の資料やスクリプトは、同じフォルダに置いて参照できる。
```

Claude Code は、全プロジェクト共通の設定と、起動したプロジェクトの設定を組み合わせて使います。

```mermaid
flowchart TB
    U["全プロジェクト共通<br>~/.claude/settings.json / skills/ / CLAUDE.md<br>ボリュームに保存"]
    P["起動したプロジェクト<br>/workspace/my-project/.claude/ と CLAUDE.md<br>プロジェクトのリポジトリで管理"]
    L["個人用<br>CLAUDE.local.md / .claude/settings.local.json<br>Git の管理外"]
    S["Claude Code のセッション"]
    U --> S
    P --> S
    L --> S
```

**`claude` は、各プロジェクトのフォルダで起動してください。** Claude Code が読み込むプロジェクトの設定は、起動したフォルダによって変わります（[公式ドキュメント](https://code.claude.com/docs/en/settings)）。

| 起動した場所 | `.claude/settings.json` | スキルと CLAUDE.md |
|---|---|---|
| `/workspace/my-project` | 読み込まれる | 起動時に読み込まれる |
| `/workspace` | **読み込まれない** | そのプロジェクトのファイルを Claude が読み書きしたときに、初めて読み込まれる |

VS Code の Claude Code 拡張機能は、VS Code で開いているフォルダを起動場所にします。拡張機能を使う場合は、コンテナに接続した状態で **ファイル > フォルダーを開く** から `/workspace/my-project` を開いてください。

## プロジェクトごとの定期実行とサービス

`/workspace` 直下の各プロジェクトに `.container/` フォルダを置くと、コンテナの起動時に中の設定が自動で登録されます。

| ファイル | 書式 | 登録のされ方 |
|---|---|---|
| `<project>/.container/crontab` | 普通の crontab 書式 | workspace-cron のプログラム `cron-<project>` として動く |
| `<project>/.container/services.conf` | supervisor の `[program:xxx]` 書式 | `%(here)s` を実際のパスに置き換えて、supervisord に登録される |

- **探す範囲:** `/workspace/*/.container/` だけです。もっと深い階層や、`.` で始まるフォルダ（`.template` など）は対象になりません
- **無効にしたプロジェクト:** `workspace-ctl disable` で無効にしたプロジェクトは登録されません（「プロジェクトを一時的に無効にする」を参照）
- **実行ユーザー:** すべて `node` ユーザーで動きます
- **環境変数:** プロキシの設定と `TZ=Asia/Tokyo` が渡されるので、許可リストの範囲で外部にも通信できます。`claude -p "..."` を定期実行することもできます

### crontab の例

```
# project-a/.container/crontab
# 作業ディレクトリはプロジェクト直下 (/workspace/project-a)
*/30 * * * * python3 scripts/collect.py >> logs/collect.log 2>&1
0 9 * * 1-5  ./scripts/daily-report.sh
```

- 時刻は日本時間です
- 秒まで指定する7項目の書式も使えます（例: `*/10 * * * * * *` = 10秒ごと）
- ジョブの出力は `~/.local/state/workspace/logs/cron-<project>.log` にも残ります
- 前のジョブが終わっていなければ、次のジョブは実行されません
- `NAME=value` の行を書くと、それより下のジョブに環境変数として渡されます
- `@hourly` / `@daily` / `@weekly` / `@monthly` / `@yearly` も使えます（`@reboot` は使えません）
- 書式に誤りがあるファイルは登録されず、`workspace-sync` が警告を出します。事前の確認は `workspace-cron -test <ファイル>` でできます

### ホストのスリープと実行時刻

cron は、ホストの PC がスリープしても時刻がずれにくい `workspace-cron`（この環境用のスケジューラ）で動かしています。

以前使っていた supercronic などのコンテナ向け cron は、「次の実行時刻まで、あと何秒待つか」を数えて待ちます。ところが、この待ち時間を数える時計は、ホストのスリープなどで WSL2 / Docker Desktop の VM が一時停止している間は進みません。そのため、止まっていた時間の分だけ実行が遅れます（例: 8:30 のジョブが 8:39 に実行される）。1日1回のような、待ち時間の長いジョブほど遅れやすくなります。

`workspace-cron` は、1秒ごとに実際の時刻を見て、実行するかどうかを判断します。VM が止まって時刻が飛んでも、再開した直後に正しい時刻で判断できます。

```mermaid
flowchart TB
    T["1秒ごとに実際の時刻を確認"] --> Q{"前回の確認から<br>予定時刻を過ぎた？"}
    Q -- "いいえ" --> T
    Q -- "はい（通常）" --> RUN["実行"]
    Q -- "はい（スリープ明けなどで時刻が飛んだ）" --> L{"予定時刻から<br>60分以内？"}
    L -- "はい" --> LATE["1回だけ実行<br>ログ: 遅れて実行"]
    L -- "いいえ" --> SKIP["実行しない<br>ログ: 実行しませんでした"]
    RUN --> T
    LATE --> T
    SKIP --> T
```

- スリープ中に予定時刻を過ぎたジョブは、**予定から60分以内**なら再開した直後に1回だけ実行します。60分より前のものは実行しません。どちらの場合もログに残ります
- 何回分も過ぎていた場合（5分ごとのジョブで30分止まっていた場合など）も、実行するのは1回だけです
- 60分の範囲は、`docker-compose.yml` の `app` の `environment` に `WORKSPACE_CRON_CATCHUP_MINUTES` を書くと変えられます（`0` にすると、過ぎたジョブは実行しません）
- 時刻が戻った場合でも、同じ予定時刻のジョブを2回実行することはありません
- VM の時計そのものがずれている（再開直後に時刻の同期が遅れる）場合は、時計が直った時点で上のように処理されます

### services.conf の例

```ini
# project-a/.container/services.conf
[program:project-a-api]
command=uv run python -m http.server 8000
directory=%(here)s/..
autorestart=true
redirect_stderr=true
stdout_logfile=/home/node/.local/state/workspace/logs/project-a-api.log
```

- `%(here)s` はこのファイルがあるフォルダ（`.container/`）を表すので、`%(here)s/..` でプロジェクト直下を指定できます
- `[program:...]` の名前は全プロジェクトで重ならないようにする必要があります。先頭にプロジェクト名を付けてください
- 設定できる項目は [supervisor のドキュメント](http://supervisord.org/configuration.html#program-x-section-settings) を参照してください

### 設定を変えたとき

| やったこと | 反映方法 |
|---|---|
| 既存プロジェクトの crontab を編集 | 何もしなくてよい（数秒以内に自動で読み直される。ホスト側で編集した場合も同じ） |
| `.container/` を持つプロジェクトを追加・削除 | `workspace-sync` |
| services.conf を追加・編集・削除 | `workspace-sync` |
| web.json を追加・編集・削除（routes・links） | `workspace-sync`（web コンテナが数秒で読み込む） |
| プロジェクトを一時的に止める・再開する | `workspace-ctl disable` / `enable`（`workspace-sync` も自動で実行される） |
| `.devcontainer/runner/` 内のファイルを編集 | **Rebuild Container** |

```mermaid
flowchart LR
    E1["プロジェクトを追加・削除<br>services.conf を編集"] --> WS["workspace-sync"]
    E2["crontab を編集"] --> WS
    WS --> GEN["設定を作り直す"] --> UP["supervisorctl update"]
    UP --> CH["設定が変わったプログラムだけ<br>起動・再起動・停止"]
    UP --> NC["変わっていないプログラムは<br>動いたまま"]
    E2 -. "保存するだけで" .-> IN["workspace-cron が変更を検知して<br>自動で読み直す"]
```

`workspace-sync` は、設定が変わったプログラムだけを再起動します。変わっていないものは動いたままです。コンテナを再起動したときも、起動時に同じ処理が自動で行われます。

### 状態とログを確認する

```
supervisorctl status                    # 一覧
supervisorctl tail -f cron-project-a    # ログを表示し続ける
supervisorctl restart project-a-api     # 再起動
supervisorctl stop project-a-api        # 一時的に止める（コンテナを再起動すると再び起動する）
```

ログは `~/.local/state/workspace/logs/` にあります。supervisord 自体のログは `~/.local/state/workspace/supervisord.log` です。どちらも再ビルドすると消えます。

### プロジェクトを一時的に無効にする

`workspace-ctl` で、プロジェクトの cron・サービス・Web 公開を**まとめて**止めたり、再開したりできます。各プロジェクトのファイル（`.container/` など）は変更しません。

```
workspace-ctl status                  # 各プロジェクトの状態（有効・無効、プログラムの状態、公開パス）
workspace-ctl disable project-a       # 無効にする（複数指定も可）
workspace-ctl enable project-a        # 有効に戻す
```

```
$ workspace-ctl status
project-a  [無効]
  cron     cron-project-a                 -
  service  project-a-api                  -
  web      /project-a/                    (無効のため未公開)
project-b  [有効]
  service  project-b-web                  RUNNING
  web      /project-b/                    -> app:8100
```

- 無効にしたプロジェクトは `/workspace/.disabled-projects` に記録されます。このリポジトリでは Git の管理外です
- **コンテナを再起動しても無効のまま**です（`supervisorctl stop` との違い）
- 切り替えると `workspace-sync` が自動で実行され、すぐに反映されます。ほかのプロジェクトのプログラムは動いたままです
- `.disabled-projects` を直接編集した場合は、`workspace-sync` を実行すると反映されます

| 止め方 | 止まる範囲 | 続く期間 |
|---|---|---|
| `supervisorctl stop <名前>` | 指定したプログラムだけ | コンテナを再起動するまで |
| `workspace-ctl disable <プロジェクト>` | そのプロジェクトの cron・サービス・Web 公開すべて | `workspace-ctl enable` するまで |

## Web インタフェース

各プロジェクトの Web サービスを、ホストのブラウザから `http://localhost:8000/<パス>/` で使えるようにする仕組みです。

- **入口は1つ:** `web` コンテナ（Caddy）が 8000 番で待ち受け、パスごとに `app` の各サービスへ振り分けます
- **この PC からだけ:** ポートは `127.0.0.1:8000` に限定して公開しているので、LAN のほかの端末からは接続できません
- **Basic 認証:** すべてのページでユーザー名とパスワードが必要です
- **一覧ページ:** `http://localhost:8000/` に、公開中のプロジェクトの一覧が表示されます

```mermaid
flowchart LR
    BR["ブラウザ"] -- "localhost:8000/project-a/" --> WEB
    subgraph WEBC["web コンテナ"]
        WEB["Caddy<br>Basic 認証"]
        INIT["web-init<br>設定を検査して<br>Caddyfile を作る"]
    end
    subgraph APPC["app コンテナ"]
        SVC1["project-a のサービス<br>0.0.0.0:8501"]
        SVC2["project-b のサービス<br>0.0.0.0:8100"]
        SYNC["workspace-sync"]
        PASS["web-passwd"]
    end
    STATE[(".devcontainer/web/state/<br>routes.json / users")]
    PJ[("各プロジェクトの<br>.container/web.json")]

    WEB -- "/project-a/ → app:8501" --> SVC1
    WEB -- "/project-b/ → app:8100" --> SVC2
    PJ -. "読む" .-> SYNC
    SYNC -- "ルート一覧を書く" --> STATE
    PASS -- "ユーザーを書く" --> STATE
    STATE -. "数秒ごとに確認<br>（読み取り専用）" .-> INIT
    INIT -- "Caddyfile を更新<br>（自動で読み直す）" --> WEB
```

### 初回の設定: Basic 認証のユーザーを作る

ユーザーがいない間は、すべてのページが 503（「Basic 認証のユーザーが未設定です」）になります。`app` コンテナのターミナルで、ユーザーを作ってください。

```
web-passwd admin          # ユーザー admin を追加する（パスワードの入力を求められる。8 文字以上）
web-passwd --list         # ユーザーの一覧
web-passwd admin          # もう一度実行すると、パスワードを変更する
web-passwd --delete admin # ユーザーを削除する
```

- ユーザーは `.devcontainer/web/state/users` に、bcrypt のハッシュで保存されます（Git の管理外）
- web コンテナは数秒で変更を読み込むので、再起動は要りません
- パスワードは、ブラウザに保存しておくと便利です

### プロジェクトのサービスを公開する

1. **サービスを `0.0.0.0` で待ち受けて起動する:** `.container/services.conf` で起動します。`127.0.0.1` だと、web コンテナから届きません

   ```ini
   [program:project-a-web]
   command=uv run python -m http.server 8100 --bind 0.0.0.0
   directory=%(here)s/..
   ```

   `0.0.0.0` にしても、届くのは proxy_net の中（web と squid）からだけです。`app` はポートを公開していないので、ホストや LAN から直接つながることはありません

2. **`.container/web.json` にパスとポートを書く:**

   ```json
   {
     "routes": [
       { "path": "/project-a", "port": 8100, "strip_prefix": true }
     ]
   }
   ```

   | 項目 | 内容 |
   |---|---|
   | `path` | 公開するパス。省略すると `/<プロジェクト名>` になります。英数字と `.` `_` `~` `-` が使えます（`/a/b` のような階層も可）。`/` は一覧ページ用なので使えません |
   | `port` | 転送先のポート（1〜65535）。転送先のホストは常に `app` です |
   | `strip_prefix` | `true` にすると、`path` を取り除いてから転送します。省略すると `false` です |

   1つのプロジェクトで、複数のルートを書くこともできます。

3. **`workspace-sync` を実行する:** `web : /project-a/ -> app:8100 (project-a)` と表示されれば登録されています。web コンテナが数秒で読み込みます

4. **ブラウザで開く:** `http://localhost:8000/project-a/`

### パスの扱い（`strip_prefix`）

| 設定 | ブラウザ → アプリに届くパス | 向いているアプリ |
|---|---|---|
| `false`（既定） | `/project-a/abc` → `/project-a/abc` | ベースパスを設定できるアプリ。Streamlit なら `--server.baseUrlPath project-a`、FastAPI なら `root_path="/project-a"` |
| `true` | `/project-a/abc` → `/abc` | ベースパスを設定できない、単純なアプリ |

アプリが画面の中で `/style.css` のように**先頭が `/` の絶対パス**を使っていると、`strip_prefix: true` でも `/project-a/` が付かずに読み込みに失敗します。できるだけ `false` にして、アプリ側でベースパスを設定してください。転送するときは、どちらの場合も `X-Forwarded-Prefix: /project-a` ヘッダーを付けます。WebSocket もそのまま中継します。

### 安全のための仕組み

- **転送先は app に限る:** web コンテナは、外部へ出られるネットワーク（ingress_net）にもつながっています。そのため、`web.json` には Caddy の設定を直接書けないようにしています。パスとポートだけを受け取り、転送先は `app:<ポート>` に固定します。プロジェクトの設定を経由して外部に転送する（squid を通らずに外へ出る）ことはできません
- **二重に検査する:** `web.json` の内容は、`workspace-sync`（警告を表示）と web コンテナ（実際の設定を作る）の両方で、同じルール（`.devcontainer/web/routes.jq`）で検査します。`routes.json` を直接書き換えても、ルールに合わないものは公開されません
- **web コンテナに見せるのは最小限:** web コンテナにマウントするのは `.devcontainer/web/state/` だけです（読み取り専用）。`/workspace` のほかのファイル（プロジェクトの `.env` や `claude.env` など）は見えません

### web コンテナのログを見る

```
docker compose -p claude_devcontainer -f .devcontainer/docker-compose.yml logs -f web
```

公開したルート、検査で外したルート（`スキップ:` の行）、アクセスログが表示されます。

## ホストで動くアプリ

ホスト（WSL）で動く Web アプリ（filemanager、diary など）も、`http://localhost:8000/` の一覧ページに「ホストのアプリ」として載せられます。一覧ページにはリンクを載せるだけで、web コンテナでは中継しません。リンクを押すと、ブラウザがアプリを直接開きます。

```mermaid
flowchart LR
    BR["ブラウザ"] -- "localhost:8000/（一覧）" --> WEB["web コンテナ"]
    BR -- "リンクから直接<br>localhost:2000/diary/" --> HOST["ホストのアプリ<br>diary / filemanager"]
    WEB -- "/herald/ など" --> APP["app コンテナのサービス"]
    APP -. "経路なし" .-x HOST
```

### 一覧に載せる

プロジェクトの `.container/web.json` に `links` を書き、`workspace-sync` を実行します。

```json
{
  "links": [
    { "title": "Book of Days", "url": "http://localhost:2000/diary/" }
  ]
}
```

- **`title`:** 一覧に表示する名前です（省略するとプロジェクト名）
- **`url`:** アプリの URL です。`http://localhost:<ポート>/...`（`127.0.0.1`・`https` も可）に限ります。外部のサイトへのリンクは作れません
- アプリのポートやパスを変えたときは、`url` を直して `workspace-sync` を実行します
- ブラウザが接続を拒否するポート（6000 など）は、エラーとして一覧の「一覧に載せていない設定」に表示します
- `workspace-ctl disable` で無効にしたプロジェクトは、一覧に載せません

### 起動しているかの表示

一覧ページでは、ホストのアプリごとに「● 起動中」か「○ 停止中」を表示します。

- 確かめるのは**一覧ページを開いているブラウザ**です。ページを開いたとき、開いている間は1分ごと、タブに戻ったときに、各アプリへ軽いリクエスト（HEAD）を送ります
- ページを開いていない間は何もしないので、サーバー側の負荷はありません
- アプリが Basic 認証を求めても（401 を返しても）、応答があれば「起動中」と表示します

### 中継しない理由

`http://localhost:8000/diary/` のように web コンテナで中継することもできますが、この環境では行いません。

- 中継すると、app コンテナの中の Claude も web コンテナ経由でホストのアプリを操作できるようになります。filemanager のように、ホストのファイル（`/mnt/c` など）を扱うアプリもあるため、コンテナの外に手が届いてしまいます
- web の Basic 認証のユーザー（`web-passwd`）は `/workspace` の中に保存しているので、Claude も追加できます。認証は、この経路を防ぐ壁になりません

リンクにする方式なら、app コンテナからホストへの経路はこれまでどおりありません。

## docker compose のプロジェクト名について

以下のコマンドの `-p claude_devcontainer` は、Dev Containers が自動で付けるプロジェクト名 `<リポジトリのフォルダ名>_devcontainer` です。クローン先のフォルダ名が `claude` 以外のときは読み替えてください。実際の名前は `docker compose ls` で確認できます。

## squid の設定

許可リストは、次の3か所に分かれています。

| 置き場所 | 内容 | Git | 反映方法 |
|---|---|---|---|
| `.devcontainer/squid/squid.conf` | Claude Code・パッケージなど、この環境が動くのに必要な宛先 | このリポジトリで管理 | squid を作り直す |
| `.devcontainer/squid/allowed_domains.txt` | 全員に共通で許可する宛先（ドキュメント・データ収集など） | このリポジトリで管理 | squid を作り直す |
| `<project>/.container/allowed_domains.txt` | そのプロジェクトで使う宛先 | 各プロジェクトのリポジトリで管理 | ホストで `squid-apply` |

```mermaid
flowchart LR
    CONF["squid.conf<br>allowed_domains.txt<br>（このリポジトリ）"]
    PROJ["各プロジェクトの<br>.container/allowed_domains.txt<br>（各プロジェクトのリポジトリ）"]
    APPLY["squid-apply（ホストで実行）<br>集めて検査し、反映"]
    ACTIVE[("ボリューム squid-active<br>app からは書けない")]
    SQUID["squid"]

    CONF -- "常に有効" --> SQUID
    PROJ --> APPLY
    APPLY -- "書き込む" --> ACTIVE
    ACTIVE -- "追加分として有効" --> SQUID
```

`/workspace` のファイルは Claude も書き換えられます。各プロジェクトの許可リストは、**ホストで `squid-apply` を実行したときだけ**反映されるようにしています。Claude がプロジェクトの許可リストに書き足しても、それだけでは通信できる範囲は広がりません。PC やコンテナを再起動したときも、squid が使うのは最後に `squid-apply` で反映したリストです。

各プロジェクトの許可リストは Git で管理するので、意図しない変更は `git diff` で確認できます。`squid-apply` を実行する前に、各プロジェクトの差分を確認してください。

### 許可するドメインを追加する

ドメインは、どのファイルでも1行1ドメインで書きます。

```
# 例
.example.com
api.example.org
```

- ドメインの先頭に `.` を付けるとサブドメインも含めて許可されます（`.github.com` → `api.github.com` なども対象）
- `#` で始まる行はコメントになります
- `.example.com` と `www.example.com` のように範囲が重なる書き方はしないでください（squid が警告を出します）
- 許可するのはポート 80/443 だけです（`Safe_ports` / `SSL_ports`）
- Claude Code の **WebFetch** はこのコンテナからページを取得するので、読ませたいサイトはこのリストに入れる必要があります。**WebSearch** は Anthropic 側で実行されるので追加は不要です

書く場所の選び方:

- **そのプロジェクトだけで使う** → `<project>/.container/allowed_domains.txt`（`new-project` で作ったプロジェクトにはひな形があります）
- **全員に共通で必要** → `.devcontainer/squid/allowed_domains.txt`

#### squid-apply で反映する（各プロジェクト）

**ホスト**のリポジトリのルートで実行します（`app` コンテナの中では実行できません）。

```
.devcontainer/squid/squid-apply
```

```
squid に反映しました (基本のリストに加えて有効なドメイン):
  .example.com                             project-a
  .example.net                             project-a, project-b
  api.example.org                          project-b
```

- 右の列は、そのドメインを指定しているプロジェクトです
- 書式に誤りがあるものはスキップして、理由を表示します。基本のリストにすでにあるもの、ほかのドメインに含まれるもの（`.example.com` があるときの `www.example.com` など）は、squid の警告を避けるために自動で省きます
- 反映すると squid が再起動し、数秒間通信が止まります
- プロジェクトのフォルダやファイルを削除した場合も、`squid-apply` を実行すると許可リストから外れます
- docker compose のプロジェクト名が `<リポジトリのフォルダ名>_devcontainer` でない場合は、`COMPOSE_PROJECT_NAME=<名前> .devcontainer/squid/squid-apply` のように指定します

#### squid を作り直して反映する（squid.conf と allowed_domains.txt）

下の「Rebuild squid」の手順で squid を作り直します。`squid-apply` で反映した追加分は、ボリュームに保存されているので消えません。

### 現在許可している宛先

`squid.conf`（基盤用）:

| 用途 | ドメイン |
|---|---|
| Claude Code（認証・API） | `.anthropic.com`, `.claude.ai`, `platform.claude.com` |
| パッケージ | `.npmjs.org`, `.npmjs.com`, `.pypi.org`, `.files.pythonhosted.org` |

`apt` はビルド時にしか使わず、ビルド時の通信は squid を経由しないため、Debian のリポジトリは許可していません。

GitHub（`.github.com`, `.githubusercontent.com`）は許可していません。コンテナ内から HTTPS の `git` / `gh`、Claude Code のプラグイン（マーケットプレイスの更新を含む）、GitHub 上のパッケージは使えません。使うときは `squid.conf` に戻します。

`allowed_domains.txt`（追加分）:

| 用途 | ドメイン |
|---|---|
| 技術ドキュメント | `code.claude.com`, `docs.claude.com`, `docs.python.org`, `.readthedocs.io`, `developer.mozilla.org`, `nodejs.org` |
| データソース | `.wikipedia.org`, `.wikimedia.org`, `arxiv.org`, `export.arxiv.org`, `.e-stat.go.jp`, `.data.go.jp`, `huggingface.co`, `.hf.co` |
| VS Code 拡張機能（コンテナへのインストール・更新） | `marketplace.visualstudio.com`, `.vsassets.io`, `.vscode-cdn.net`, `.vscode-unpkg.net` |
| Microsoft | `.microsoft.com` |
| Google API | `.googleapis.com` |

最新の内容は `allowed_domains.txt` を確認してください。`squid-apply` で反映したプロジェクトごとの追加分は、`squid-apply` を実行したときの表示で確認できます。

### squid のアクセスログを確認する

ホスト側で次のコマンドを実行すると、`access.log` を確認できます。

```
docker compose -p claude_devcontainer -f .devcontainer/docker-compose.yml exec squid tail -f /var/log/squid/access.log
```

`TCP_DENIED/403` の行が、拒否された通信です。Claude が必要とした宛先を調べるときに使います。

### Rebuild squid

`.devcontainer/squid/squid.conf` か `allowed_domains.txt` を修正した場合は、squid のコンテナを作り直します（`app` の再ビルドは不要です）。各プロジェクトの許可リストは、これではなく `squid-apply` で反映します。

```
docker compose -p claude_devcontainer -f .devcontainer/docker-compose.yml up -d --force-recreate squid
```

設定の誤りで squid が起動しないときは、ログを確認します。

```
docker compose -p claude_devcontainer -f .devcontainer/docker-compose.yml logs squid
```

### squid イメージの更新

squid はこの環境の通信制限を担う部分なので、セキュリティ修正が入るよう、あえてバージョンを固定せず `ubuntu/squid:latest` をもとにしています（`.devcontainer/squid/Dockerfile`）。

ただし、Docker は手元にあるイメージを自動では取り直さないので、**更新は自動では入りません。** ときどき、ホスト側で次のコマンドを実行して最新版に入れ替えてください。

```
docker compose -p claude_devcontainer -f .devcontainer/docker-compose.yml build --pull squid
docker compose -p claude_devcontainer -f .devcontainer/docker-compose.yml up -d --force-recreate squid
```

`squid-apply` で反映した追加分はボリューム `squid-active` に保存されているので、イメージを更新しても消えません。

更新後に squid が起動しないときは、新しい版で `squid.conf` の書き方が変わった可能性があります。`logs squid` で原因を確認してください（「Rebuild squid」を参照）。

squid が止まると `app` コンテナは外部に出られなくなるので、通信がすべて止まります。通信制限が外れて何でも通るようにはなりません。

すぐに直せないときは、動いていた版に固定して一時的にしのぎます。

```
docker images --digests ubuntu/squid
# .devcontainer/squid/Dockerfile の FROM を ubuntu/squid@sha256:<動いていた版のダイジェスト> に書き換えて build する
```

## トラブルシューティング

### `~/.claude` の所有者が root:root になっている場合

Dockerfile で `~/.claude` を `node` ユーザーが作成しているので、新しく作られるボリュームの所有者は node:node になります。ただし、この対応より前に作られたボリュームは root:root のまま残っていることがあります。その場合は、一度だけ所有者を変更します。

```
docker compose -p claude_devcontainer -f .devcontainer/docker-compose.yml exec -u root app chown -R 1000:1000 /home/node/.claude
```

### VS Code の拡張機能がコンテナにインストールされない

「This extension is disabled in this workspace because it is defined to run in the Remote Extension Host」と表示されるのに、**Install in Dev Container** を押すと「End of central directory record signature not found」になる場合です。

原因は、拡張機能の取得先のドメインを squid が拒否していることです。VS Code は zip の代わりにエラーページを受け取り、それを zip として開こうとして失敗します。`allowed_domains.txt` の「VS Code 拡張機能」の項目が揃っていることを確認し、squid を作り直してから、もう一度インストールしてください。

- VS Code が使う取得先は、VS Code のバージョンによって増えることがあります。アクセスログ（`TCP_DENIED/403`）で拒否されたドメインを確認してください
- どうしても入らないときは、コンテナ内で VSIX を取得して直接インストールできます: `<VS Code サーバーの bin>/code-server --install-extension <ファイル>.vsix`

### `curl: (56) CONNECT tunnel failed, response 403` になる

宛先が squid の許可リストに入っていません。アクセスログで宛先を確認し、必要なら許可リストに追加します。

### `git push` / `git clone` が失敗する

- SSH（`git@github.com:...`、ポート 22）は使えません。HTTPS の URL を使ってください
- GitHub 以外のホスト（GitLab など）を使う場合は、許可リストに追加が必要です

### Node.js の `fetch` が `fetch failed`（`EAI_AGAIN`）になる

Node.js の `fetch` や `http(s)` は、初期設定では `HTTPS_PROXY` などの環境変数を使いません。そのため、squid を経由せずに直接つなごうとして失敗します。この環境では `docker-compose.yml` で `NODE_USE_ENV_PROXY=1` を設定し、コンテナ全体でプロキシの環境変数を使わせています（`node --use-env-proxy` と同じ効果）。

- 通信先の規制は squid が行うので、この設定で制限が緩むことはありません
- `NO_PROXY` にある `localhost` / `127.0.0.1` へは、プロキシを通さず直接つながります
- `env | grep NODE_USE_ENV_PROXY` で何も表示されないときは、Rebuild Container を実行してください

Python の `requests` / `urllib` や `curl`、`npm`、`pip`、`uv` は、もともとプロキシの環境変数を使うので、特別な設定は要りません。

### Python パッケージをインストールしたい

Debian trixie では、システムの Python に `pip install` できません (PEP 668)。仮想環境を作ってからインストールしてください。

```
python3 -m venv .venv && . .venv/bin/activate && pip install <package>
# または uv を使う
uv venv && uv pip install <package>
```

### `http://localhost:8000/` がうまく表示されない

| 表示 | 原因と対処 |
|---|---|
| 503「Basic 認証のユーザーが未設定です」 | `web-passwd <ユーザー名>` でユーザーを作る |
| 401（パスワードを何度も聞かれる） | ユーザー名かパスワードが違う。`web-passwd <ユーザー名>` でパスワードを設定し直す |
| 404「Not Found」 | そのパスが公開されていない。`workspace-sync` の出力か、一覧ページの「公開されていない設定」で理由を確認する |
| 502 | サービスが動いていないか、`127.0.0.1` で待ち受けている。`supervisorctl status` で状態を確認し、`0.0.0.0` で待ち受けるようにする |
| 接続できない | web コンテナが動いていない。`docker compose ... ps` と `logs web` で確認する。ホストで 8000 番をほかのプログラムが使っている場合も起動できない |
| 画面は出るが、CSS や画像が読み込まれない | アプリが先頭 `/` の絶対パスを使っている。アプリ側でベースパスを設定し、`strip_prefix` を `false` にする |

### `workspace-sync` で `CANT_REREAD` などのエラーが出る

どこかの `services.conf` に誤りがあります。エラーに表示されたファイルを直して、もう一度 `workspace-sync` を実行してください。設定を直すまで反映は止まりますが、動いているプログラムはそのまま動き続けます。

### `supervisorctl` で `unix:///tmp/supervisor.sock no such file` になる

supervisord が起動していません。コンテナの起動時に設定の誤りで止まった可能性があります。`~/.local/state/workspace/supervisord.log` で原因を確認して設定を直し、手動で起動してください。

```
supervisord -c /etc/supervisor/supervisord.conf
```

supervisord が止まっても、コンテナ自体は動いたままです。

### ログイン情報を完全にリセットしたい

```
docker volume ls | grep claude-code-config
docker volume rm <上で表示されたボリューム名>
```

## セキュリティ上の注意

- 許可リストに載っているドメインには自由に通信できます。たとえば GitHub を許可していると、gist や push でデータを外に出すこともできます。扱うデータの機密度に合わせて、許可リストは最小限にしてください
- 各プロジェクトの `allowed_domains.txt` は Claude も書き換えられます。`squid-apply` を実行する前に `git diff` で、見覚えのないドメインが増えていないか、`.com` のように広すぎる指定がないかを確認してください
- `/workspace` に置いたファイルは、すべて Claude から読めます。`.env` や認証情報をリポジトリに置かないでください
- `.container/` を持つリポジトリを `/workspace` に clone すると、次の `workspace-sync` かコンテナの起動で、中のコマンドが**自動的に実行されます**。中身を確認していない第三者のリポジトリを clone するときは注意してください。Claude が `.container/` に書いたファイルも同じように実行されます
- `http://localhost:8000/` は Basic 認証で守られていますが、通信は暗号化されていません（HTTP）。この PC の中だけで使う前提です。`docker-compose.yml` の `127.0.0.1:8000:8000` を `8000:8000` に変えて LAN に公開する場合は、パスワードが平文で流れることに注意してください
