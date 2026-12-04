// export-storage-tmp - TEMPORARY, READ-ONLY edge function for the Storage migration (Phase 3).
//
// Deployed in the SOURCE project (Lovable Cloud) only while files are being copied; removed
// right after. It never writes, moves or deletes anything.
//
// Security
//  - Each request body is signed with Ed25519 (header x-migration-signature, base64).
//    Only the PUBLIC key is in this file; the private key exists only on the operator's
//    machine and is destroyed when the migration finishes.
//  - The signed body carries `aud` (this function's name) and `ts` (ms); clock skew > 120 s
//    is rejected. After EXPIRES_AT every request gets 410.
//  - Fixed bucket allowlist (the application's buckets). Any other bucket -> 403.
//  - No paths, URLs or file contents are written to logs. Responses are Cache-Control: no-store.
//
// Actions (POST, JSON body)
//  - buckets:   configuration of the allowlisted buckets + ids of the other buckets (no content)
//  - list:      one page of one "folder" (Storage API list(), limit 1000)
//  - sign:      signed download URLs (createSignedUrls, 600 s, <= 100 paths)
//  - hash:      server-side SHA-256 and size of each object (<= 25 paths, <= 20 MB in total)

import { createClient } from "https://esm.sh/@supabase/supabase-js@2.75.0";

const FUNCTION_NAME = "export-storage-tmp";
const PUBLIC_KEY_B64 = "01XDIIhJcWlmdOySRrNObZ4xnhnpCiuTSLHjloK671s=";
const EXPIRES_AT = Date.parse("2026-12-11T23:59:59.000Z");
const MAX_SKEW_MS = 120_000;
const MAX_BODY_BYTES = 256 * 1024;
const MAX_HASH_BYTES = 20 * 1024 * 1024;

const ALLOWED_BUCKETS = new Set([
  "blog-images",
  "chat-attachments",
  "document-images",
  "knowledge-documents",
  "prescription-files",
  "prescription-files-pages",
]);

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });

const b64ToBytes = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
const toHex = (buf: ArrayBuffer) =>
  Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, "0")).join("");

function validPath(p: unknown): p is string {
  if (typeof p !== "string" || p.length === 0 || p.length > 1024) return false;
  if (p.startsWith("/") || p.includes("\0") || p.includes("\\")) return false;
  return !p.split("/").some((seg) => seg === ".." || seg === ".");
}

function validPrefix(p: unknown): p is string {
  return p === "" || validPath(p);
}

async function authenticate(req: Request): Promise<{ ok: true; body: any } | { ok: false; res: Response }> {
  if (!Number.isFinite(EXPIRES_AT) || Date.now() > EXPIRES_AT) {
    return { ok: false, res: json(410, { error: "expired" }) };
  }
  if (req.method !== "POST") return { ok: false, res: json(405, { error: "method_not_allowed" }) };
  const sig = req.headers.get("x-migration-signature");
  if (!sig) return { ok: false, res: json(401, { error: "unauthorized" }) };
  const raw = new Uint8Array(await req.arrayBuffer());
  if (raw.length === 0 || raw.length > MAX_BODY_BYTES) return { ok: false, res: json(413, { error: "bad_body_size" }) };
  let valid = false;
  try {
    const key = await crypto.subtle.importKey("raw", b64ToBytes(PUBLIC_KEY_B64), { name: "Ed25519" }, false, ["verify"]);
    valid = await crypto.subtle.verify({ name: "Ed25519" }, key, b64ToBytes(sig), raw);
  } catch {
    valid = false;
  }
  if (!valid) return { ok: false, res: json(401, { error: "unauthorized" }) };
  let body: any;
  try {
    body = JSON.parse(new TextDecoder().decode(raw));
  } catch {
    return { ok: false, res: json(400, { error: "bad_json" }) };
  }
  if (body?.aud !== FUNCTION_NAME) return { ok: false, res: json(401, { error: "unauthorized" }) };
  if (typeof body.ts !== "number" || Math.abs(Date.now() - body.ts) > MAX_SKEW_MS) {
    return { ok: false, res: json(401, { error: "stale_request" }) };
  }
  return { ok: true, body };
}

Deno.serve(async (req) => {
  const auth = await authenticate(req);
  if (!auth.ok) return auth.res;
  const body = auth.body;

  const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  try {
    if (body.action === "buckets") {
      const { data, error } = await supabase.storage.listBuckets();
      if (error) return json(502, { error: "list_buckets_failed", detail: error.message });
      return json(200, {
        buckets: data
          .filter((b) => ALLOWED_BUCKETS.has(b.id))
          .map((b) => ({
            id: b.id,
            name: b.name,
            public: b.public,
            file_size_limit: b.file_size_limit ?? null,
            allowed_mime_types: b.allowed_mime_types ?? null,
          })),
        other_bucket_ids: data.filter((b) => !ALLOWED_BUCKETS.has(b.id)).map((b) => b.id),
      });
    }

    const bucket = body.bucket;
    if (typeof bucket !== "string" || !ALLOWED_BUCKETS.has(bucket)) return json(403, { error: "bucket_not_allowed" });

    if (body.action === "list") {
      const prefix = body.prefix ?? "";
      const offset = Number.isInteger(body.offset) && body.offset >= 0 ? body.offset : 0;
      if (!validPrefix(prefix)) return json(400, { error: "bad_prefix" });
      const { data, error } = await supabase.storage.from(bucket).list(prefix, {
        limit: 1000,
        offset,
        sortBy: { column: "name", order: "asc" },
      });
      if (error) return json(502, { error: "list_failed", detail: error.message });
      return json(200, {
        entries: data.map((e: any) => ({
          name: e.name,
          is_folder: e.id === null,
          size: e.metadata?.size ?? null,
          mimetype: e.metadata?.mimetype ?? null,
          cache_control: e.metadata?.cacheControl ?? null,
          etag: e.metadata?.eTag ?? null,
          last_modified: e.metadata?.lastModified ?? null,
          updated_at: e.updated_at ?? null,
        })),
      });
    }

    const paths = body.paths;
    if (!Array.isArray(paths) || paths.length === 0 || !paths.every(validPath)) {
      return json(400, { error: "bad_paths" });
    }

    if (body.action === "sign") {
      if (paths.length > 100) return json(400, { error: "too_many_paths" });
      const { data, error } = await supabase.storage.from(bucket).createSignedUrls(paths, 600);
      if (error) return json(502, { error: "sign_failed", detail: error.message });
      return json(200, { urls: data.map((d: any) => ({ path: d.path, url: d.signedUrl, error: d.error })) });
    }

    if (body.action === "hash") {
      if (paths.length > 25) return json(400, { error: "too_many_paths" });
      const out = [];
      let total = 0;
      for (const p of paths) {
        const { data, error } = await supabase.storage.from(bucket).download(p);
        if (error || !data) {
          out.push({ path: p, error: error?.message ?? "download_failed" });
          continue;
        }
        const buf = await data.arrayBuffer();
        total += buf.byteLength;
        if (total > MAX_HASH_BYTES) return json(413, { error: "hash_batch_too_large" });
        out.push({ path: p, size: buf.byteLength, sha256: toHex(await crypto.subtle.digest("SHA-256", buf)) });
      }
      return json(200, { hashes: out });
    }

    return json(400, { error: "unknown_action" });
  } catch (e) {
    return json(500, { error: "internal_error", detail: e instanceof Error ? e.message : String(e) });
  }
});
