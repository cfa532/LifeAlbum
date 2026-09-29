const association = {
  applinks: {
    details: [{
      appIDs: ["96LBXG78A7.uk.inoku.lifedrive"],
      components: [{ "/": "/share/*" }, { "/": "/ipfs/*" }],
    }],
  },
};

const escapeHTML = value => value.replace(/[&<>"']/g, c => ({
  "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
})[c]);

export default {
  async fetch(request) {
    const url = new URL(request.url);
    if (!["GET", "HEAD"].includes(request.method)) return new Response("Method not allowed", { status: 405 });
    if (["/.well-known/apple-app-site-association", "/apple-app-site-association"].includes(url.pathname)) {
      return new Response(request.method === "HEAD" ? null : JSON.stringify(association), {
        headers: { "Content-Type": "application/json", "Cache-Control": "public, max-age=3600" },
      });
    }
    const route = url.pathname.match(/^\/(share|ipfs)\/([A-Za-z0-9_-]+)$/);
    const node = url.searchParams.get("n") || "";
    if (!route || url.searchParams.getAll("n").length > 1 ||
        (node && !/^[A-Za-z0-9_-]{27}$/.test(node)) ||
        (route[1] === "share" && (!node || !/^[A-Za-z0-9_-]{22,64}$/.test(route[2]))) ||
        (route[1] === "ipfs" && !/^(Qm[1-9A-HJ-NP-Za-km-z]{44}|b[a-z2-7]{9,127}|z[1-9A-HJ-NP-Za-km-z]{9,127})$/.test(route[2]))) {
      return new Response("Invalid LifeDrive shared-file link", { status: 400 });
    }
    const query = new URLSearchParams();
    if (node) query.set("n", node);
    const name = (url.searchParams.get("name") || "").slice(0, 255);
    if (name) query.set("name", name);
    const app = `lifedrive://${route[1]}/${route[2]}?${query}`;
    const browser = `http://drive.lepan.org/?n=${encodeURIComponent(node)}#share=${route[2]}`;
    // LifeDrive exists only on iPhone and iPad, and there an installed app
    // takes the link before this page is ever reached. Everywhere else the
    // "Open in LifeDrive" choice cannot work, so a token share goes straight to
    // the browser client. An iPad in desktop mode reports a Mac and is sent on
    // too; it can still open the app from Files or a tapped link.
    if (route[1] === "share" && !/iPhone|iPad|iPod/.test(request.headers.get("User-Agent") || "")) {
      return new Response(null, {
        status: 302,
        headers: { Location: browser, "Cache-Control": "no-store", "Referrer-Policy": "no-referrer" },
      });
    }
    const html = `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Shared file · LifeDrive</title>
<style>
/* Colours, type and buttons follow the LifeDrive web app (apps/inoku-web-demo/src/styles.css). */
:root{--ink:#20302b;--muted:#6e7772;--paper:#f5f3ed;--surface:#fffefa;--moss:#597568;--terracotta:#d9684a;--terracotta-dark:#bd563c;--line:#e3dfd6}
*{box-sizing:border-box}
body{margin:0;min-height:100vh;padding:12vh 16px 32px;color:var(--ink);font:17px/1.6 "Avenir Next",Avenir,Inter,ui-sans-serif,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;background:radial-gradient(circle at 75% 0%,rgba(228,235,230,.72),transparent 26%),var(--paper)}
main{max-width:34rem;margin:0 auto;padding:28px;border:1px solid var(--line);border-radius:22px;background:var(--surface);box-shadow:0 18px 50px rgba(48,50,43,.09)}
.brand{display:flex;align-items:center;gap:10px;margin-bottom:22px;font-weight:650}
.mark{position:relative;display:grid;width:34px;height:34px;place-items:center;border-radius:12px 12px 12px 5px;background:var(--terracotta);transform:rotate(-4deg)}
.mark::before{position:absolute;width:18px;height:18px;border:2px solid rgba(255,255,255,.82);border-radius:50%;content:""}
.mark i{width:6px;height:6px;border-radius:50%;background:#fff}
h1{margin:0;font-size:clamp(30px,6vw,40px);font-weight:560;letter-spacing:-1.5px;line-height:1.08;overflow-wrap:anywhere}
p{color:var(--muted)}
code{overflow-wrap:anywhere;color:var(--ink)}
.button{display:flex;min-height:44px;margin:14px 0;align-items:center;justify-content:center;padding:0 16px;border-radius:12px;font-size:16px;font-weight:650;text-decoration:none}
.open{border:1px solid var(--terracotta);background:var(--terracotta);color:#fff;box-shadow:0 7px 18px rgba(217,104,74,.18)}
.open:hover{border-color:var(--terracotta-dark);background:var(--terracotta-dark)}
.browser{border:1px solid var(--line);background:rgba(255,254,250,.85);color:var(--ink)}
.browser:hover{border-color:#d3cec5;background:#fff}
</style>
<main><div class="brand"><span class="mark"><i></i></span>LifeDrive</div>
<h1>${escapeHTML(name || "Shared file")}</h1><p>Open this file in LifeDrive and save it on your node.</p>
<a class="button open" href="${escapeHTML(app)}">Open in LifeDrive</a>
${route[1] === "share" ? `<a class="button browser" href="${escapeHTML(browser)}">Continue in browser</a>` : `<p>LifeDrive saves the file by pinning this IPFS CID:</p><code>${escapeHTML(route[2])}</code><p>After saving, use the file’s context menu in LifeDrive to download it to your iPhone.</p>`}
<p>If LifeDrive is already installed, use Open in LifeDrive above. Otherwise open this link on a device with LifeDrive installed.</p></main></html>`;
    return new Response(request.method === "HEAD" ? null : html, {
      headers: {
        "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store",
        "Referrer-Policy": "no-referrer", "X-Content-Type-Options": "nosniff",
        "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'",
      },
    });
  },
};
