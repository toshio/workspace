# squid コンテナ。セキュリティ修正が入るよう、あえてバージョンを固定しない
# (README「squid イメージの更新」参照。更新は docker compose build --pull squid)
FROM ubuntu/squid:latest

# squid-apply が書き込む追加の許可リストの置き場所。
# 名前付きボリューム squid-active を初めて作るとき、この中身がコピーされる。
# 空の ACL を避けるため、どこにも一致しない予約ドメイン .invalid を入れておく
RUN mkdir -p /etc/squid/active \
    && printf '# squid-apply が書き込む追加の許可リスト (まだ反映されていません)\n.invalid\n' > /etc/squid/active/extra_domains.txt \
    && chmod 644 /etc/squid/active/extra_domains.txt
