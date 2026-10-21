// Serves the built app on http://localhost:5173, the backend's default
// ALLOWED_ORIGIN: files from zig-out/bin and assets as they are, the
// runtime from the root, and template.html for any other path, since
// routes are client-side.
//
//   zig build && node scripts/serve.mjs
//
// Node >= 18, no dependencies.
import { createServer } from "node:http";
import { existsSync, readFileSync, statSync } from "node:fs";
import { dirname, extname, join, normalize, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
if (!existsSync(join(root, "zig-out/bin/vapor.wasm"))) {
  console.error("no zig-out/bin/vapor.wasm; run `zig build` first");
  process.exit(1);
}

const mime = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript",
  ".wasm": "application/wasm",
  ".css": "text/css",
  ".svg": "image/svg+xml",
  ".woff2": "font/woff2",
};

createServer((req, res) => {
  let path = decodeURIComponent(new URL(req.url, "http://x").pathname);
  if (path === "/bundle.min.js" || path === "/browser.min.js") path = "/zig-out/bin" + path;
  const file = normalize(join(root, path));
  // Only the app's own files: never the rest of the repository (backend/.env).
  const served = [join(root, "zig-out/bin/"), join(root, "assets/")];
  if (extname(path)) {
    if (!served.some((dir) => file.startsWith(dir))) return res.writeHead(404).end("not found");
    if (!existsSync(file) || !statSync(file).isFile()) return res.writeHead(404).end("not found");
    res.writeHead(200, { "content-type": mime[extname(path)] ?? "application/octet-stream" });
    return res.end(readFileSync(file));
  }
  res.writeHead(200, { "content-type": mime[".html"] });
  res.end(readFileSync(join(root, "template.html")));
}).listen(5173, "localhost", () => console.log("ryven: http://localhost:5173"));
