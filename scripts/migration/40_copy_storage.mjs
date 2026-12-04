#!/usr/bin/env node
// 40_copy_storage.mjs - Storage migration (Phase 3) and incremental sync before the cutover.
//
// Copies every object of the application buckets from the SOURCE project (Lovable Cloud) to the
// DESTINATION project, exclusively through the official Storage API:
//   source:      temporary edge function export-storage-tmp (read-only: list, signed download URLs, hash)
//   destination: temporary edge function import-storage-tmp (signed upload URLs, list, hash, remove)
// Both functions only accept request bodies signed with the Ed25519 private key kept in STATE_DIR.
//
// Integrity: for every object the SHA-256 computed by the SOURCE server, the SHA-256 of the bytes
// downloaded here and the SHA-256 computed by the DESTINATION server must be equal, as well as size,
// content type and cache-control. Uploads > 6 MB use TUS resumable uploads (x-signature).
// Idempotent and resumable: a state file records each verified object; re-runs skip them.
//
// Privacy: paths, signed URLs and tokens are never printed. Output = counts, bytes and short ids
// (first 10 hex chars of sha256(bucket/path)). STATE_DIR must be private (mode 700) and is deleted
// when the migration ends. Nothing from STATE_DIR goes to Git.
//
// Usage (env: STATE_DIR, SRC_FN_URL, SRC_BASE, SRC_AUTH?, DST_FN_URL, DST_BASE, DST_APIKEY?, DST_AUTH?)
//   node 40_copy_storage.mjs keygen
//   node 40_copy_storage.mjs render <template.ts> <out.ts> <expires-iso>
//   node 40_copy_storage.mjs inventory            # read-only, both sides
//   node 40_copy_storage.mjs copy [--mirror]      # copy new/changed; --mirror also removes extras at destination
//   node 40_copy_storage.mjs verify               # fresh listing + server-side SHA-256 on both sides

import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";

const SMALL_LIMIT = 6 * 1024 * 1024;
const TUS_CHUNK = 6 * 1024 * 1024;
const HASH_BATCH_FILES = 25;
const HASH_BATCH_BYTES = 20 * 1024 * 1024;
const CONCURRENCY = 4;
const BUCKETS = [
  "blog-images",
  "chat-attachments",
  "document-images",
  "knowledge-documents",
  "prescription-files",
  "prescription-files-pages",
];

const env = (k, required = true) => {
  const v = process.env[k];
  if (required && !v) die(`missing env ${k}`);
  return v;
};
function die(msg) {
  console.error(`ERRO: ${msg}`);
  process.exit(1);
}
const sha256 = (buf) => crypto.createHash("sha256").update(buf).digest("hex");
const sid = (bucket, p) => sha256(`${bucket}/${p}`).slice(0, 10);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const mb = (n) => (n / 1048576).toFixed(1) + " MB";

function stateDir() {
  const d = env("STATE_DIR");
  if (!fs.existsSync(d)) fs.mkdirSync(d, { recursive: true, mode: 0o700 });
  const mode = fs.statSync(d).mode & 0o777;
  if (process.platform !== "win32" && mode !== 0o700) die(`STATE_DIR must have mode 700 (has ${mode.toString(8)})`);
  return d;
}
function writeJson(file, obj) {
  const tmp = `${file}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(obj, null, 1), { mode: 0o600 });
  fs.renameSync(tmp, file);
}
const readJson = (file, dflt) => (fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, "utf8")) : dflt);

// ---------------------------------------------------------------- signed function calls
let PRIV = null;
function privKey() {
  if (!PRIV) {
    const f = path.join(stateDir(), "ed25519.pem");
    if (!fs.existsSync(f)) die("no key in STATE_DIR (run keygen)");
    PRIV = crypto.createPrivateKey(fs.readFileSync(f));
  }
  return PRIV;
}

async function withRetry(label, fn, attempts = 5) {
  let last;
  for (let i = 0; i < attempts; i++) {
    try {
      return await fn();
    } catch (e) {
      last = e;
      if (e && e.fatal) throw e;
      await sleep(1000 * 2 ** i);
    }
  }
  throw new Error(`${label}: ${last?.message ?? last}`);
}

function fatal(msg) {
  const e = new Error(msg);
  e.fatal = true;
  return e;
}

async function callFn(side, payload) {
  const url = env(side === "src" ? "SRC_FN_URL" : "DST_FN_URL");
  const aud = new URL(url).pathname.split("/").pop();
  const auth = process.env[side === "src" ? "SRC_AUTH" : "DST_AUTH"];
  return withRetry(`${side}:${payload.action}`, async () => {
    const body = JSON.stringify({ ...payload, aud, ts: Date.now() });
    const sig = crypto.sign(null, Buffer.from(body), privKey()).toString("base64");
    const headers = { "content-type": "application/json", "x-migration-signature": sig };
    if (auth) {
      headers.authorization = `Bearer ${auth}`;
      headers.apikey = auth;
    }
    const res = await fetch(url, { method: "POST", headers, body });
    const text = await res.text();
    let data;
    try {
      data = JSON.parse(text);
    } catch {
      data = { error: "non_json", status: res.status };
    }
    if (res.status >= 500 || res.status === 429) throw new Error(`HTTP ${res.status} ${data.error ?? ""}`);
    if (!res.ok) throw fatal(`${side}:${payload.action} HTTP ${res.status} ${data.error ?? ""}`);
    return data;
  });
}

// ---------------------------------------------------------------- inventory
async function listAll(side, bucket) {
  const out = [];
  const queue = [""];
  while (queue.length) {
    const prefix = queue.shift();
    for (let offset = 0; ; offset += 1000) {
      const { entries } = await callFn(side, { action: "list", bucket, prefix, offset });
      for (const e of entries) {
        const full = prefix ? `${prefix}/${e.name}` : e.name;
        if (e.is_folder) queue.push(full);
        else
          out.push({
            path: full,
            size: e.size,
            mimetype: e.mimetype,
            cache_control: e.cache_control,
            etag: e.etag,
            last_modified: e.last_modified,
          });
      }
      if (entries.length < 1000) break;
    }
  }
  out.sort((a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));
  return out;
}

async function inventory(side) {
  const b = await callFn(side, { action: "buckets" });
  const objects = {};
  for (const bucket of BUCKETS) objects[bucket] = await listAll(side, bucket);
  return { buckets: b.buckets, other_bucket_ids: b.other_bucket_ids ?? [], objects };
}

function summarize(inv) {
  const rows = {};
  for (const bucket of BUCKETS) {
    const objs = inv.objects[bucket] ?? [];
    rows[bucket] = { objects: objs.length, bytes: objs.reduce((s, o) => s + (o.size ?? 0), 0) };
  }
  return rows;
}

function cfgKey(c) {
  if (!c) return "absent";
  const mimes = c.allowed_mime_types ? [...c.allowed_mime_types].sort().join(",") : "null";
  return `public=${c.public}|limit=${c.file_size_limit ?? "null"}|mimes=${mimes}`;
}

function mimeAllowed(mime, allowed) {
  if (!allowed || allowed.length === 0) return true;
  const base = (mime ?? "").split(";")[0].trim().toLowerCase();
  return allowed.some((a) => {
    a = a.toLowerCase();
    return a.endsWith("/*") ? base.startsWith(a.slice(0, -1)) : base === a;
  });
}

async function cmdInventory() {
  const dir = stateDir();
  const src = await inventory("src");
  const dst = await inventory("dst");
  writeJson(path.join(dir, "src_inventory.json"), src);
  writeJson(path.join(dir, "dst_inventory.json"), dst);
  const s = summarize(src);
  const d = summarize(dst);
  console.log("bucket | origem (objetos, bytes) | destino (objetos, bytes) | config igual");
  let problems = 0;
  for (const bucket of BUCKETS) {
    const sc = src.buckets.find((x) => x.id === bucket);
    const dc = dst.buckets.find((x) => x.id === bucket);
    const same = cfgKey(sc) === cfgKey(dc);
    console.log(`${bucket} | ${s[bucket].objects}, ${s[bucket].bytes} | ${d[bucket].objects}, ${d[bucket].bytes} | ${same ? "sim" : "NAO"}`);
    if (!same) console.log(`   origem:  ${cfgKey(sc)}\n   destino: ${cfgKey(dc)}`);
    // Pre-check against the SOURCE configuration (the destination will be aligned to it).
    for (const o of src.objects[bucket]) {
      if (sc?.file_size_limit && o.size > sc.file_size_limit) {
        problems++;
        console.log(`   VIOLA limite de tamanho da origem: ${sid(bucket, o.path)} (${o.size})`);
      }
      if (!mimeAllowed(o.mimetype, sc?.allowed_mime_types)) {
        problems++;
        console.log(`   VIOLA MIME permitido da origem: ${sid(bucket, o.path)} (${o.mimetype})`);
      }
    }
  }
  const nulls = BUCKETS.flatMap((b) => src.objects[b].filter((o) => o.size == null || o.mimetype == null));
  console.log(`outros buckets na origem (fora do escopo, nao lidos): ${src.other_bucket_ids.join(", ") || "-"}`);
  console.log(`objetos sem size/mimetype na origem: ${nulls.length}`);
  console.log(`objetos que violariam limites do bucket: ${problems}`);
  return { src, dst, problems };
}

// ---------------------------------------------------------------- transfer
async function download(url) {
  const base = new URL(env("SRC_BASE"));
  const u = new URL(url, base);
  u.protocol = base.protocol;
  u.host = base.host;
  return withRetry("download", async () => {
    const res = await fetch(u);
    if (res.status >= 500 || res.status === 429) throw new Error(`HTTP ${res.status}`);
    if (!res.ok) throw fatal(`download HTTP ${res.status}`);
    return Buffer.from(await res.arrayBuffer());
  });
}

const encPath = (p) => p.split("/").map(encodeURIComponent).join("/");

function dstHeaders(extra = {}) {
  const h = { ...extra };
  const key = process.env.DST_APIKEY;
  if (key) h.apikey = key;
  return h;
}

async function uploadSmall(bucket, obj, token, buf) {
  const url = `${env("DST_BASE")}/storage/v1/object/upload/sign/${bucket}/${encPath(obj.path)}?token=${encodeURIComponent(token)}`;
  return withRetry("upload", async () => {
    const res = await fetch(url, {
      method: "PUT",
      headers: dstHeaders({
        "content-type": obj.mimetype ?? "application/octet-stream",
        "cache-control": obj.cache_control ?? "no-cache",
        "x-upsert": "true",
      }),
      body: buf,
    });
    if (res.status >= 500 || res.status === 429) throw new Error(`HTTP ${res.status}`);
    if (!res.ok) throw fatal(`upload HTTP ${res.status} ${(await res.text()).slice(0, 200)}`);
  });
}

// TUS 1.0.0 (creation + core), as documented for Supabase Storage resumable uploads.
// cacheControl in TUS metadata is the max-age number (the server stores "max-age=<n>").
function tusCacheValue(cc) {
  const m = /^max-age=(\d+)$/.exec(cc ?? "");
  if (!m) throw fatal(`cache-control nao suportado via TUS: ${cc}`);
  return m[1];
}

async function uploadTus(bucket, obj, token, buf, dir) {
  const endpoint = `${env("DST_BASE")}/storage/v1/upload/resumable/sign`;
  const resumeFile = path.join(dir, "tus_resume.json");
  const resume = readJson(resumeFile, {});
  const key = `${bucket}/${obj.path}|${sha256(buf)}`;
  const b64 = (s) => Buffer.from(s, "utf8").toString("base64");
  const common = { "Tus-Resumable": "1.0.0", "x-signature": token, "x-upsert": "true" };

  let location = resume[key];
  let offset = 0;
  if (location) {
    const h = await fetch(location, { method: "HEAD", headers: dstHeaders(common) });
    if (h.ok && h.headers.get("upload-offset") != null) {
      offset = Number(h.headers.get("upload-offset"));
      console.log(`   TUS ${sid(bucket, obj.path)}: retomado a partir de ${offset} de ${buf.length} bytes`);
    } else location = null;
  }
  if (!location) {
    const meta = [
      `bucketName ${b64(bucket)}`,
      `objectName ${b64(obj.path)}`,
      `contentType ${b64(obj.mimetype ?? "application/octet-stream")}`,
      `cacheControl ${b64(tusCacheValue(obj.cache_control))}`,
    ].join(",");
    const res = await fetch(endpoint, {
      method: "POST",
      headers: dstHeaders({ ...common, "Upload-Length": String(buf.length), "Upload-Metadata": meta }),
    });
    if (res.status !== 201) throw new Error(`tus create HTTP ${res.status} ${(await res.text()).slice(0, 200)}`);
    const loc = new URL(res.headers.get("location"), endpoint);
    const base = new URL(env("DST_BASE"));
    loc.protocol = base.protocol;
    loc.host = base.host;
    location = loc.toString();
    resume[key] = location;
    writeJson(resumeFile, resume);
    offset = 0;
  }
  let failures = 0;
  while (offset < buf.length) {
    const chunk = buf.subarray(offset, Math.min(offset + TUS_CHUNK, buf.length));
    try {
      const res = await fetch(location, {
        method: "PATCH",
        headers: dstHeaders({ ...common, "Upload-Offset": String(offset), "Content-Type": "application/offset+octet-stream" }),
        body: chunk,
      });
      if (res.status !== 204) throw new Error(`tus patch HTTP ${res.status}`);
      offset = Number(res.headers.get("upload-offset"));
      failures = 0;
      // Test hook (local rehearsal only): abort the whole process after the first chunk.
      if (process.env.STORAGE_COPY_TEST_ABORT_AFTER_FIRST_CHUNK === "1" && offset < buf.length) process.exit(9);
    } catch (e) {
      if (++failures > 5) throw e;
      await sleep(1000 * 2 ** failures);
      const h = await fetch(location, { method: "HEAD", headers: dstHeaders(common) });
      if (!h.ok) throw new Error(`tus head HTTP ${h.status}`);
      offset = Number(h.headers.get("upload-offset"));
    }
  }
  delete resume[key];
  writeJson(resumeFile, resume);
}

function batches(objs) {
  const out = [];
  let cur = [];
  let bytes = 0;
  for (const o of objs) {
    if (cur.length && (cur.length >= HASH_BATCH_FILES || bytes + o.size > HASH_BATCH_BYTES)) {
      out.push(cur);
      cur = [];
      bytes = 0;
    }
    cur.push(o);
    bytes += o.size;
  }
  if (cur.length) out.push(cur);
  return out;
}

async function pool(items, n, fn) {
  let i = 0;
  const workers = Array.from({ length: Math.min(n, items.length) }, async () => {
    while (i < items.length) {
      const idx = i++;
      await fn(items[idx], idx);
    }
  });
  await Promise.all(workers);
}

async function hashMap(side, bucket, objs) {
  const m = new Map();
  for (const b of batches(objs)) {
    const { hashes } = await callFn(side, { action: "hash", bucket, paths: b.map((o) => o.path) });
    for (const h of hashes) m.set(h.path, h);
  }
  return m;
}

async function cmdCopy(mirror) {
  const dir = stateDir();
  const stateFile = path.join(dir, "state.json");
  const state = readJson(stateFile, {});
  const { src, dst, problems } = await cmdInventory();
  if (problems > 0) die("ha objetos que violam a configuracao dos buckets; nada foi copiado");

  // Align destination bucket configuration with the source (Storage API).
  for (const bucket of BUCKETS) {
    const sc = src.buckets.find((x) => x.id === bucket);
    const dc = dst.buckets.find((x) => x.id === bucket);
    if (!sc) die(`bucket ${bucket} ausente na origem`);
    if (!dc) die(`bucket ${bucket} ausente no destino`);
    if (cfgKey(sc) !== cfgKey(dc)) {
      const r = await callFn("dst", { action: "update_bucket", bucket, config: sc });
      if (cfgKey(r.bucket) !== cfgKey(sc)) die(`configuracao de ${bucket} nao ficou igual a da origem`);
      console.log(`bucket ${bucket}: configuracao alinhada com a origem`);
    }
  }

  const totals = { skipped: 0, copied: 0, bytes: 0, tus: 0, removed: 0 };
  for (const bucket of BUCKETS) {
    const dstByPath = new Map(dst.objects[bucket].map((o) => [o.path, o]));
    const todo = src.objects[bucket].filter((o) => {
      const st = state[`${bucket}/${o.path}`];
      const d = dstByPath.get(o.path);
      const unchanged =
        st && st.size === o.size && st.etag === o.etag && st.last_modified === o.last_modified && d && d.size === o.size;
      if (unchanged) totals.skipped++;
      return !unchanged;
    });

    for (const batch of batches(todo)) {
      const paths = batch.map((o) => o.path);
      const srcHash = await hashMap("src", bucket, batch);
      const { urls } = await callFn("src", { action: "sign", bucket, paths });
      const { uploads } = await callFn("dst", { action: "sign_upload", bucket, paths });
      const urlBy = new Map(urls.map((u) => [u.path, u]));
      const tokBy = new Map(uploads.map((u) => [u.path, u]));
      const dlHash = new Map();
      await pool(batch, CONCURRENCY, async (o) => {
        const id = sid(bucket, o.path);
        const sh = srcHash.get(o.path);
        const u = urlBy.get(o.path);
        const t = tokBy.get(o.path);
        if (!sh?.sha256 || !u?.url || !t?.token) die(`falha ao preparar ${id}`);
        const buf = await download(u.url);
        const h = sha256(buf);
        if (h !== sh.sha256 || buf.length !== sh.size || buf.length !== o.size) die(`integridade do download ${id}`);
        if (buf.length > SMALL_LIMIT) {
          await uploadTus(bucket, o, t.token, buf, dir);
          totals.tus++;
        } else {
          await uploadSmall(bucket, o, t.token, buf);
        }
        dlHash.set(o.path, h);
      });
      const dstHash = await hashMap("dst", bucket, batch);
      for (const o of batch) {
        const dh = dstHash.get(o.path);
        if (!dh?.sha256 || dh.sha256 !== dlHash.get(o.path) || dh.size !== o.size) die(`integridade no destino ${sid(bucket, o.path)}`);
        state[`${bucket}/${o.path}`] = { size: o.size, etag: o.etag, last_modified: o.last_modified, sha256: dh.sha256 };
        totals.copied++;
        totals.bytes += o.size;
      }
      writeJson(stateFile, state);
      console.log(`${bucket}: +${batch.length} (total copiados ${totals.copied}, ${mb(totals.bytes)})`);
    }

    if (mirror) {
      const srcPaths = new Set(src.objects[bucket].map((o) => o.path));
      const extra = dst.objects[bucket].filter((o) => !srcPaths.has(o.path)).map((o) => o.path);
      for (let i = 0; i < extra.length; i += 100) {
        const { removed } = await callFn("dst", { action: "remove", bucket, paths: extra.slice(i, i + 100) });
        totals.removed += removed.length;
        for (const p of extra.slice(i, i + 100)) delete state[`${bucket}/${p}`];
      }
      writeJson(stateFile, state);
    }
  }
  console.log(
    `copia concluida: copiados ${totals.copied} (${mb(totals.bytes)}, ${totals.tus} via TUS), ja verificados ${totals.skipped}, removidos no destino ${totals.removed}`,
  );
}

async function cmdVerify() {
  const dir = stateDir();
  const src = await inventory("src");
  const dst = await inventory("dst");
  const report = { buckets: {}, ok: true };
  for (const bucket of BUCKETS) {
    const sc = src.buckets.find((x) => x.id === bucket);
    const dc = dst.buckets.find((x) => x.id === bucket);
    const s = src.objects[bucket];
    const d = dst.objects[bucket];
    const dBy = new Map(d.map((o) => [o.path, o]));
    const sPaths = new Set(s.map((o) => o.path));
    const missing = s.filter((o) => !dBy.has(o.path)).length;
    const extra = d.filter((o) => !sPaths.has(o.path)).length;
    let metaDiff = 0;
    for (const o of s) {
      const x = dBy.get(o.path);
      if (x && (x.size !== o.size || x.mimetype !== o.mimetype || x.cache_control !== o.cache_control)) metaDiff++;
    }
    const sh = await hashMap("src", bucket, s);
    const dh = await hashMap("dst", bucket, d);
    let shaDiff = 0;
    let hashErrors = 0;
    for (const o of s) {
      const a = sh.get(o.path);
      const b = dh.get(o.path);
      if (!a?.sha256 || (dBy.has(o.path) && !b?.sha256)) hashErrors++;
      else if (b && (a.sha256 !== b.sha256 || a.size !== b.size)) shaDiff++;
    }
    const pathListHash = (arr) => sha256(arr.map((o) => o.path).join("\n"));
    const r = {
      config_equal: cfgKey(sc) === cfgKey(dc),
      src_objects: s.length,
      dst_objects: d.length,
      src_bytes: s.reduce((t, o) => t + o.size, 0),
      dst_bytes: d.reduce((t, o) => t + o.size, 0),
      path_list_equal: pathListHash(s) === pathListHash(d),
      missing_at_dst: missing,
      extra_at_dst: extra,
      metadata_diff: metaDiff,
      sha256_diff: shaDiff,
      hash_errors: hashErrors,
      sha256_verified: s.length - shaDiff - hashErrors - missing,
    };
    r.ok = r.config_equal && r.path_list_equal && !missing && !extra && !metaDiff && !shaDiff && !hashErrors;
    report.ok &&= r.ok;
    report.buckets[bucket] = r;
  }
  writeJson(path.join(dir, "verify_report.json"), report);
  console.log(JSON.stringify(report, null, 1));
  if (!report.ok) process.exit(2);
}

// ---------------------------------------------------------------- key and rendering
function cmdKeygen() {
  const dir = stateDir();
  const f = path.join(dir, "ed25519.pem");
  if (fs.existsSync(f)) die("key already exists in STATE_DIR");
  const { privateKey, publicKey } = crypto.generateKeyPairSync("ed25519");
  fs.writeFileSync(f, privateKey.export({ format: "pem", type: "pkcs8" }), { mode: 0o600 });
  const raw = publicKey.export({ format: "der", type: "spki" }).subarray(-32).toString("base64");
  fs.writeFileSync(path.join(dir, "public.b64"), raw + "\n", { mode: 0o600 });
  console.log(`chave publica: ${raw}`);
}

function cmdRender(tpl, out, expires) {
  if (!tpl || !out || !expires || Number.isNaN(Date.parse(expires))) die("usage: render <template.ts> <out.ts> <expires-iso>");
  const pub = fs.readFileSync(path.join(stateDir(), "public.b64"), "utf8").trim();
  const src = fs.readFileSync(tpl, "utf8");
  if (!src.includes("__PUBLIC_KEY_B64__") || !src.includes("__EXPIRES_AT__")) die("template without placeholders");
  fs.mkdirSync(path.dirname(out), { recursive: true });
  fs.writeFileSync(out, src.replace("__PUBLIC_KEY_B64__", pub).replace("__EXPIRES_AT__", new Date(expires).toISOString()));
  console.log(`gerado ${out} (expira ${new Date(expires).toISOString()})`);
}

const [cmd, ...args] = process.argv.slice(2);
try {
  if (cmd === "keygen") cmdKeygen();
  else if (cmd === "render") cmdRender(...args);
  else if (cmd === "inventory") await cmdInventory();
  else if (cmd === "copy") await cmdCopy(args.includes("--mirror"));
  else if (cmd === "verify") await cmdVerify();
  else die("comando: keygen | render | inventory | copy [--mirror] | verify");
} catch (e) {
  die(e?.message ?? String(e));
}
