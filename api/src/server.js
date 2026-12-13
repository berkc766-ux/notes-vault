// Plain Node.js HTTP server for the Notes Vault API (runs in Azure Container Apps).
import http from "node:http";
import { randomUUID } from "node:crypto";
import { requireUser, AuthError } from "./auth.js";
import {
  presignUpload, presignDownload, deleteObject, putNote, getNote, listNotes, deleteNote,
} from "./aws.js";

const PORT = Number(process.env.PORT || 8080);
const ALLOWED_ORIGINS = (process.env.ALLOWED_ORIGINS || "").split(",").map((s) => s.trim()).filter(Boolean);
const MAX_TITLE = 120;

const safeFileName = (name) => String(name || "file").replace(/[^\w.\- ]+/g, "_").slice(0, 100) || "file";

function corsHeaders(origin) {
  if (!origin || !ALLOWED_ORIGINS.includes(origin)) return {};
  return {
    "Access-Control-Allow-Origin": origin,
    "Access-Control-Allow-Methods": "GET,POST,DELETE,OPTIONS",
    "Access-Control-Allow-Headers": "Authorization,Content-Type",
    "Access-Control-Max-Age": "600",
    Vary: "Origin",
  };
}

function send(res, status, body, extra) {
  res.writeHead(status, { ...extra, ...(body === undefined ? {} : { "Content-Type": "application/json" }) });
  res.end(body === undefined ? undefined : JSON.stringify(body));
}

async function readJson(req) {
  let data = "";
  for await (const chunk of req) {
    data += chunk;
    if (data.length > 10_000) throw new Error("Body too large");
  }
  try { return JSON.parse(data || "{}"); } catch { return {}; }
}

// ---------- Routes ----------
async function route(req, user, path) {
  const m = path.match(/^\/api\/notes(?:\/([\w-]+))?(\/download)?$/);
  if (!m) return [404, { error: "not_found" }];
  const [, noteId, download] = m;

  if (!noteId && req.method === "GET") {
    const notes = await listNotes(user.userId);
    notes.sort((a, b) => String(b.createdAt).localeCompare(String(a.createdAt)));
    return [200, notes.map(({ userId, s3Key, ...rest }) => rest)];
  }

  if (!noteId && req.method === "POST") {
    const body = await readJson(req);
    const title = String(body.title || "").trim().slice(0, MAX_TITLE);
    if (!title) return [400, { error: "title_required" }];
    const fileName = safeFileName(body.fileName);
    const contentType = String(body.contentType || "application/octet-stream").slice(0, 100);
    const id = randomUUID();
    const key = `uploads/${user.userId}/${id}/${fileName}`;
    await putNote({
      userId: user.userId, noteId: id, title, fileName, contentType, s3Key: key,
      status: "pending", // the AWS Lambda sets "processed" once the file lands in S3
      createdAt: new Date().toISOString(),
    });
    return [201, { noteId: id, uploadUrl: await presignUpload(key, contentType) }];
  }

  if (noteId) {
    const note = await getNote(user.userId, noteId);
    if (!note) return [404, { error: "not_found" }];
    if (download && req.method === "GET") return [200, { url: await presignDownload(note.s3Key, note.fileName) }];
    if (!download && req.method === "DELETE") {
      await deleteObject(note.s3Key);
      await deleteNote(user.userId, noteId);
      return [204, undefined];
    }
  }
  return [405, { error: "method_not_allowed" }];
}

http.createServer(async (req, res) => {
  const cors = corsHeaders(req.headers.origin);
  const path = new URL(req.url, "http://localhost").pathname;
  try {
    if (req.method === "OPTIONS") return send(res, 204, undefined, cors);
    if (path === "/api/health") return send(res, 200, { ok: true }, cors);

    const user = await requireUser({ headers: { get: (h) => req.headers[h.toLowerCase()] } });
    const [status, body] = await route(req, user, path);
    send(res, status, body, cors);
  } catch (err) {
    if (err instanceof AuthError) {
      console.warn(`401: ${err.message}`);
      return send(res, 401, { error: "unauthorized" }, cors);
    }
    console.error(err);
    send(res, 500, { error: "internal_error" }, cors);
  }
}).listen(PORT, () => console.log(`Notes Vault API listening on :${PORT}`));
