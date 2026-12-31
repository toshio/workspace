# Node.js 公式イメージ (Node.js 26 LTS / Debian 13 trixie の slim 版)
FROM node:26-trixie-slim

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=Asia/Tokyo \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8

# ビルド時は squid を経由しないため、必要なツールはここでインストールしておく
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    git \
    gnupg \
    jq \
    less \
    procps \
    python3 \
    python3-bcrypt \
    python3-pip \
    python3-venv \
    supervisor \
    tzdata \
    unzip \
    vim \
    zip \
    && mkdir -p /etc/apt/keyrings \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update && apt-get install -y --no-install-recommends gh \
    && ln -snf /usr/share/zoneinfo/$TZ /etc/localtime && echo $TZ > /etc/timezone \
    && rm -rf /var/lib/apt/lists/*

# プロジェクトごとの cron / サービスを動かす仕組み (README「プロジェクトごとの定期実行とサービス」参照)
COPY runner/supervisord.conf /etc/supervisor/supervisord.conf
COPY --chmod=755 runner/container-init runner/workspace-sync runner/new-project runner/web-passwd runner/workspace-ctl runner/workspace-cron /usr/local/bin/
# web.json の検査ルール (web コンテナと共通。README「Web インタフェース」参照)
COPY web/routes.jq web/links.jq /usr/local/share/web/

ENV NPM_CONFIG_PREFIX=/home/node/.npm-global
ENV PATH="/home/node/.local/bin:/home/node/.npm-global/bin:${PATH}"

USER node
WORKDIR /workspace

# 名前付きボリュームの初回作成時に、この所有者 (node:node) が引き継がれる
RUN mkdir -p /home/node/.claude

RUN npm install -g @anthropic-ai/claude-code

# uv (Python のパッケージ・仮想環境管理)。~/.local/bin にインストールされる
RUN curl -LsSf https://astral.sh/uv/install.sh | sh
