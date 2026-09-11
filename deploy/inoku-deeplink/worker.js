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
    const browser = `http://drive.inoku.uk/?n=${encodeURIComponent(node)}#share=${route[2]}`;
    const html = `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Shared file · LifeDrive</title>
<style>body{font:17px system-ui;line-height:1.6;max-width:34rem;margin:12vh auto;padding:24px;color:#172a25;background:#f8faf8}h1{line-height:1.2}a{display:block;margin:16px 0;color:#08654a}code{overflow-wrap:anywhere} .open{padding:12px 18px;background:#08654a;color:white;border-radius:10px;text-align:center;text-decoration:none}</style>
<h1>${escapeHTML(name || "Shared file")}</h1><p>Open this file in LifeDrive and save it on your node.</p>
<a class="open" href="${escapeHTML(app)}">Open in LifeDrive</a>
${route[1] === "share" ? `<a href="${escapeHTML(browser)}">Continue in browser</a>` : `<p>LifeDrive saves the file by pinning this IPFS CID:</p><code>${escapeHTML(route[2])}</code><p>After saving, use the file’s context menu in LifeDrive to download it to your iPhone.</p>`}
<p>If LifeDrive is already installed, use Open in LifeDrive above. Otherwise open this link on a device with LifeDrive installed.</p></html>`;
    return new Response(request.method === "HEAD" ? null : html, {
      headers: {
        "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store",
        "Referrer-Policy": "no-referrer", "X-Content-Type-Options": "nosniff",
        "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'",
      },
    });
  },
};
