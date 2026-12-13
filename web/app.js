import { PublicClientApplication } from "https://cdn.jsdelivr.net/npm/@azure/msal-browser@4/+esm";

const cfg = window.NOTES_CONFIG;
const scopes = [`api://${cfg.clientId}/access_as_user`];

// ---------- Google Analytics 4 ----------
window.dataLayer = window.dataLayer || [];
window.gtag = function () { window.dataLayer.push(arguments); };
if (cfg.gaMeasurementId) {
  const s = document.createElement("script");
  s.async = true;
  s.src = `https://www.googletagmanager.com/gtag/js?id=${cfg.gaMeasurementId}`;
  document.head.appendChild(s);
  gtag("js", new Date());
  gtag("config", cfg.gaMeasurementId);
}

// ---------- Microsoft Entra ID sign-in (MSAL) ----------
const msal = new PublicClientApplication({
  auth: {
    clientId: cfg.clientId,
    authority: `https://login.microsoftonline.com/${cfg.tenantId}`,
    redirectUri: window.location.origin + "/",
  },
  cache: { cacheLocation: "sessionStorage" },
});

const $ = (id) => document.getElementById(id);

async function getToken() {
  const account = msal.getActiveAccount();
  try {
    return (await msal.acquireTokenSilent({ scopes, account })).accessToken;
  } catch {
    await msal.acquireTokenRedirect({ scopes, account });
  }
}

async function api(path, options = {}) {
  const token = await getToken();
  const res = await fetch(`${cfg.apiBaseUrl}${path}`, {
    ...options,
    headers: { ...(options.headers || {}), Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
  });
  if (!res.ok) throw new Error(`API ${res.status}`);
  return res.status === 204 ? null : res.json();
}

// ---------- UI ----------
function showSignedIn(account) {
  $("signed-out").hidden = true;
  $("signed-in").hidden = false;
  $("sign-in").hidden = true;
  $("sign-out").hidden = false;
  $("user-name").textContent = account.name || account.username;
  loadNotes();
}

const fmtSize = (n) => (n == null ? "–" : n < 1024 ? `${n} B` : n < 1048576 ? `${(n / 1024).toFixed(1)} KB` : `${(n / 1048576).toFixed(1)} MB`);
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

async function loadNotes() {
  const notes = await api("/notes");
  $("empty").hidden = notes.length > 0;
  $("notes").innerHTML = notes.map((n) => `
    <tr>
      <td>${esc(n.title)}</td>
      <td>${esc(n.fileName)}</td>
      <td>${fmtSize(n.sizeBytes)}</td>
      <td><span class="badge ${esc(n.status)}">${esc(n.status)}</span></td>
      <td>${new Date(n.createdAt).toLocaleString()}</td>
      <td class="actions">
        <button class="secondary" data-download="${esc(n.noteId)}">Download</button>
        <button class="danger" data-delete="${esc(n.noteId)}">Delete</button>
      </td>
    </tr>`).join("");
  // Lambda marks uploads "processed" a few seconds later; refresh until it does.
  if (notes.some((n) => n.status === "pending")) setTimeout(loadNotes, 3000);
}

$("upload-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const file = $("file").files[0];
  const title = $("title").value.trim();
  if (!file || !title) return;
  const contentType = file.type || "application/octet-stream";
  $("upload-btn").disabled = true;
  $("upload-status").textContent = "Uploading…";
  try {
    const { uploadUrl } = await api("/notes", {
      method: "POST",
      body: JSON.stringify({ title, fileName: file.name, contentType }),
    });
    const put = await fetch(uploadUrl, { method: "PUT", body: file, headers: { "Content-Type": contentType } });
    if (!put.ok) throw new Error(`S3 ${put.status}`);

    // GA4 custom event
    gtag("event", "upload_note", { file_type: contentType, file_size_kb: Math.round(file.size / 1024) });

    $("upload-status").textContent = "Uploaded ✔";
    e.target.reset();
    await loadNotes();
  } catch (err) {
    $("upload-status").textContent = `Upload failed: ${err.message}`;
  } finally {
    $("upload-btn").disabled = false;
  }
});

$("notes").addEventListener("click", async (e) => {
  const dl = e.target.dataset.download;
  const del = e.target.dataset.delete;
  if (dl) {
    const { url } = await api(`/notes/${dl}/download`);
    gtag("event", "download_note");
    window.location.href = url;
  } else if (del && confirm("Delete this note?")) {
    await api(`/notes/${del}`, { method: "DELETE" });
    await loadNotes();
  }
});

$("refresh").addEventListener("click", loadNotes);
$("sign-in").addEventListener("click", () => msal.loginRedirect({ scopes }));
$("sign-out").addEventListener("click", () => msal.logoutRedirect());

// ---------- Start ----------
await msal.initialize();
const result = await msal.handleRedirectPromise();
if (result?.account) {
  msal.setActiveAccount(result.account);
  gtag("event", "login", { method: "Microsoft Entra ID" });
}
const account = msal.getActiveAccount() || msal.getAllAccounts()[0];
if (account) {
  msal.setActiveAccount(account);
  showSignedIn(account);
}
