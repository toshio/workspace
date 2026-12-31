// __PROJECT__ の Web アプリ (ホストの WSL で動かす)。ここから作り始める。
//
// 使い方: npm start   (常駐させるときは __PROJECT__.service。README.md を参照)
//   - config.json の title・basePath・server.host・server.port を使う
//   - この 4 項目は http://localhost:8000/ の一覧に載せるときにも読まれるので、名前と意味を変えないこと

import { readFileSync } from "node:fs";
import { createServer } from "node:http";

type Config = { title?: string; basePath?: string; server?: { host?: string; port?: number } };

const cfg: Config = JSON.parse(readFileSync(new URL("../config.json", import.meta.url), "utf8"));
const title = cfg.title || "__PROJECT__";
const base = (cfg.basePath ?? "").replace(/\/+$/, ""); // "/app/" → "/app"、"" はそのまま
const host = cfg.server?.host ?? "0.0.0.0";
const port = cfg.server?.port ?? __PORT__;

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

createServer((req, res) => {
  const path = new URL(req.url ?? "/", "http://localhost").pathname;
  if (base && (path === "/" || path === base)) {
    res.writeHead(302, { Location: `${base}/` }).end();
    return;
  }
  if (path !== `${base}/`) {
    res.writeHead(404, { "Content-Type": "text/plain; charset=utf-8" }).end("Not Found");
    return;
  }
  res.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" });
  res.end(`<!doctype html><html lang="ja"><head><meta charset="utf-8"><title>${esc(title)}</title></head>` +
    `<body><h1>${esc(title)}</h1><p>ここにアプリを作ります。</p></body></html>`);
}).listen(port, host, () => console.log(`${title}: http://localhost:${port}${base}/`));
