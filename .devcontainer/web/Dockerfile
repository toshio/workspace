# web コンテナ: Caddy による 8000 番のリバースプロキシ (README「Web インタフェース」参照)
# セキュリティ修正が入るよう、squid と同じくメジャーバージョンだけを指定している
FROM caddy:2

RUN apk add --no-cache jq

COPY routes.jq links.jq /usr/local/share/web/
COPY --chmod=755 web-init /usr/local/bin/web-init

CMD ["/usr/local/bin/web-init"]
