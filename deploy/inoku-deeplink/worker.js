import appIcon from "../../apps/inoku-web-demo/src/assets/ledrive-icon.png";
import { downloadLanguage, installerLandingPage, installerLanguageScript } from "./download-page.js";

const association = {
  applinks: {
    details: [{
      appIDs: ["96LBXG78A7.uk.inoku.lifedrive"],
      components: [{ "/": "/share/*" }, { "/": "/ipfs/*" }],
    }],
  },
};

// Android App Links verification for the manifest's autoVerify filter. One
// package, three signers: Google Play's original app-signing key (still in
// Play's own Asset Links snippet), Play's upgraded classical key, and the
// direct APK's key (Play Console > App integrity > App signing).
const assetLinks = [{
  relation: ["delegate_permission/common.handle_all_urls"],
  target: {
    namespace: "android_app",
    package_name: "uk.inoku.lifedrive",
    sha256_cert_fingerprints: [
      "A9:43:B6:81:67:7B:EB:5F:6C:A7:24:9C:E2:DB:36:0D:0E:5E:CD:8E:30:2D:DC:6A:66:43:79:88:4B:BC:46:D6",
      "C9:A6:94:68:92:99:58:42:34:C2:F3:52:C1:71:20:9B:04:5B:25:40:19:20:4D:33:B6:19:9F:82:20:ED:88:EB",
      "94:D9:A7:DC:08:44:58:EA:04:E7:94:11:82:0A:E6:1A:80:CB:91:43:FF:1C:6B:8F:59:07:53:24:C9:26:89:01",
    ],
  },
}];

const installerFiles = new Map([
  ["/download/LePan-Setup-windows-x64.exe", "LePan-Setup-windows-x64.exe"],
  ["/download/LePan-Setup-macos-arm64.pkg", "LePan-Setup-macos-arm64.pkg"],
  ["/download/LePan-Setup-macos-x64.pkg", "LePan-Setup-macos-x64.pkg"],
]);
const installerAliases = new Map([
  ["/download/windows", "/download/LePan-Setup-windows-x64.exe"],
  ["/download/macos-arm64", "/download/LePan-Setup-macos-arm64.pkg"],
  ["/download/macos-x64", "/download/LePan-Setup-macos-x64.pkg"],
  ["/download/android", "/download/LePan.apk"],
]);
const installerOrigin = "https://github.com/cfa532/lifedrive-installer/releases/latest/download";
// The direct-flavor Android APK lives in its own fixed-tag release, which is never marked
// latest, so installer releases and the Shanghai mirror's "latest" lookup are unaffected.
const androidPackage = {
  path: "/download/LePan.apk",
  origin: "https://github.com/cfa532/lifedrive-installer/releases/download/lepan-android",
  file: "LePan-android.apk",
  saveAs: "LePan.apk",
  type: "application/vnd.android.package-archive",
};

const escapeHTML = value => value.replace(/[&<>"']/g, c => ({
  "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
})[c]);

const downloadInstaller = async (request, filename, { origin = installerOrigin, saveAs = filename, type } = {}) => {
  const headers = new Headers();
  for (const name of ["Range", "If-Modified-Since", "If-None-Match"]) {
    const value = request.headers.get(name);
    if (value) headers.set(name, value);
  }
  headers.set("User-Agent", "LePan installer download");
  const upstream = await fetch(new Request(`${origin}/${filename}`, {
    method: request.method,
    headers,
    redirect: "follow",
  }), {
    // The latest alias is deliberately short-lived so a new release reaches
    // every Cloudflare location quickly. Installer files are well below the
    // free-plan 512 MB cache-object limit and are streamed, never buffered.
    cf: { cacheEverything: true, cacheTtl: 300 },
  });
  if (!upstream.ok && upstream.status !== 304) {
    await upstream.body?.cancel();
    return new Response("This LePan download is temporarily unavailable.", {
      status: 502,
      headers: { "Cache-Control": "no-store" },
    });
  }
  const responseHeaders = new Headers(upstream.headers);
  responseHeaders.delete("Set-Cookie");
  responseHeaders.set("Cache-Control", "public, max-age=300, s-maxage=300");
  if (type) responseHeaders.set("Content-Type", type);
  responseHeaders.set("Content-Disposition", `attachment; filename="${saveAs}"`);
  responseHeaders.set("X-Content-Type-Options", "nosniff");
  return new Response(request.method === "HEAD" ? null : upstream.body, {
    status: upstream.status,
    statusText: upstream.statusText,
    headers: responseHeaders,
  });
};

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (!["GET", "HEAD"].includes(request.method)) return new Response("Method not allowed", { status: 405 });
    // ledrive.org is a second name for shared links only; the site lives on lepan.org.
    if (url.hostname === "ledrive.org" &&
        !/^\/(share|ipfs)\/|^\/(\.well-known\/)?apple-app-site-association$|^\/\.well-known\/assetlinks\.json$/.test(url.pathname)) {
      url.hostname = "lepan.org";
      return Response.redirect(url.toString(), 301);
    }
    if (url.pathname === "/index.html") {
      url.pathname = "/";
      return Response.redirect(url.toString(), 308);
    }
    // English at /, /support, ...; translations at /zh-hans/, /zh-hant/support, /ja/privacy, ...
    const sitePage = url.pathname.match(/^(?:\/(zh-hans|zh-hant|ja))?(?:\/(support|privacy|delete-data)?)?(\.html|\/)?$/);
    const pagePath = sitePage && (sitePage[1] ? `/${sitePage[1]}/` : "/") + (sitePage[2] || "");
    if (sitePage || url.pathname.startsWith("/help-assets/")) {
      if (sitePage && url.pathname !== pagePath) {
        url.pathname = pagePath;
        return Response.redirect(url.toString(), 308);
      }
      const assetURL = new URL(url);
      if (sitePage) assetURL.pathname = `${sitePage[1] ? `/${sitePage[1]}` : ""}/${sitePage[2] || "index"}.html`;
      const asset = await env.ASSETS.fetch(new Request(assetURL, request));
      const response = new Response(asset.body, asset);
      response.headers.set("X-Content-Type-Options", "nosniff");
      response.headers.set("Referrer-Policy", "no-referrer");
      response.headers.set("Content-Security-Policy", "default-src 'none'; img-src 'self'; style-src 'self'; script-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'");
      return response;
    }
    // These prefixes are reserved by the public help routes, never share links.
    if (/^\/(support|privacy|delete-data)/.test(url.pathname) || /^\/(zh-hans|zh-hant|ja)\//.test(url.pathname)) {
      return new Response("Page not found", { status: 404 });
    }
    const alias = installerAliases.get(url.pathname);
    if (alias) {
      return new Response(null, {
        status: 302,
        headers: { Location: alias, "Cache-Control": "public, max-age=86400" },
      });
    }
    if (url.pathname === "/download/app-icon.png") {
      return new Response(request.method === "HEAD" ? null : appIcon, {
        headers: {
          "Content-Type": "image/png",
          "Cache-Control": "public, max-age=86400",
          "X-Content-Type-Options": "nosniff",
        },
      });
    }
    if (url.pathname === "/download/language.js") {
      return new Response(request.method === "HEAD" ? null : installerLanguageScript, {
        headers: {
          "Content-Type": "text/javascript; charset=utf-8",
          "Cache-Control": "public, max-age=0, must-revalidate",
          "X-Content-Type-Options": "nosniff",
        },
      });
    }
    if (["/download", "/download/"].includes(url.pathname)) {
      const language = downloadLanguage(request);
      return new Response(request.method === "HEAD" ? null : installerLandingPage(language), {
        headers: {
          "Content-Type": "text/html; charset=utf-8",
          // Browser language varies per request; avoid a shared cached translation.
          "Cache-Control": "private, max-age=0, must-revalidate",
          "Content-Language": language,
          "Vary": "Accept-Language",
          "Content-Security-Policy": "default-src 'none'; img-src 'self'; script-src 'self'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'",
          "Referrer-Policy": "no-referrer",
          "X-Content-Type-Options": "nosniff",
        },
      });
    }
    const installer = installerFiles.get(url.pathname);
    if (installer) return downloadInstaller(request, installer);
    if (url.pathname === androidPackage.path) return downloadInstaller(request, androidPackage.file, androidPackage);
    if (["/.well-known/apple-app-site-association", "/apple-app-site-association"].includes(url.pathname)) {
      return new Response(request.method === "HEAD" ? null : JSON.stringify(association), {
        headers: { "Content-Type": "application/json", "Cache-Control": "public, max-age=3600" },
      });
    }
    if (url.pathname === "/.well-known/assetlinks.json") {
      return new Response(request.method === "HEAD" ? null : JSON.stringify(assetLinks), {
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
    // The browser client on plain HTTP, so it talks to the sender's node
    // directly: every upload, download and preview goes between the visitor
    // and that node on its Leither port, and none through Cloudflare or a
    // gateway. An HTTPS page could reach the node only through a proxy. iOS
    // keeps its app-open choice beside the same browser fallback.
    const browser = `http://drive.lepan.org/?n=${encodeURIComponent(node)}#share=${route[2]}`;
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
