import { copyFile, readFile, readdir, unlink, writeFile } from "node:fs/promises";
import { createHash } from "node:crypto";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import vue from "@vitejs/plugin-vue";
import { defineConfig } from "vite";

const outputDirectory = fileURLToPath(new URL("./dist/lifedrive-web", import.meta.url));
const releaseManifest = fileURLToPath(new URL("./public/lifedrive-release.json", import.meta.url));

const leitherModuleLoader = String.raw`(() => {
  const value = (candidate) => typeof candidate === "string" ? candidate.trim() : "";
  let bootstrap = {};
  try {
    if (typeof window.getParam === "function") bootstrap = window.getParam() || {};
  } catch {}
  const query = new URLSearchParams(window.location.search);
  // The one published application. A Leither bootstrap or an explicit ?aid=
  // still wins; without either, the shared client is this application.
  const appId = value(bootstrap.aid) || value(bootstrap.mid) || value(query.get("aid")) || value(query.get("mid")) || "FKI2uZtAp6ZjUeecxQ4PvBq4bvK";
  const version = value(bootstrap.ver) || value(query.get("ver")) || "last";
  let nodeOrigin = window.location.origin;
  if (Array.isArray(bootstrap.ips) && bootstrap.ips.length > 0) {
    const index = Number.isInteger(bootstrap.CurNode) ? bootstrap.CurNode : 0;
    const address = value(bootstrap.ips[index]) || value(bootstrap.ips[0]);
    if (address) {
      try {
        nodeOrigin = new URL(/^https?:\/\//i.test(address) ? address : "http://" + address).origin;
      } catch {}
    }
  }
  if (!appId) {
    document.body.textContent = "LifeDrive could not determine its Leither application ID.";
    return;
  }
  const module = document.createElement("script");
  module.type = "module";
  module.crossOrigin = "anonymous";
  // Every host that serves this page is a Leither node or a domain bound to the
  // application, drive.lepan.org included, so the bundle is the published
  // object's own file. Leither answers /lifedrive.js at a bound domain's root
  // with the boot page, not the bundle.
  const gateway = location.origin === "https://gw.lepan.org"
    && location.pathname.match(/^\/n\/[A-Za-z0-9_-]{27}(?=\/entry$)/);
  module.src = nodeOrigin + (gateway ? gateway[0] + "/web/__LEPAN_WEB_BUILD__" : "")
    + "/mm/" + encodeURIComponent(appId) + ":" + encodeURIComponent(version) + "/lifedrive.js";
  document.head.appendChild(module);
})()`;

function leitherEntryBootstrap() {
  return {
    name: "lifedrive-leither-entry-bootstrap",
    apply: "build" as const,
    enforce: "post" as const,
    transformIndexHtml(html: string) {
      const withBarePaths = html.replace(
        /(src|href)="\.\/([^"?#]+(?:[?#][^"]*)?)"/g,
        (_match, attribute: string, path: string) => `${attribute}="${path}"`,
      );
      const entryPattern = /<script\b(?=[^>]*\btype="module")(?=[^>]*\bsrc="lifedrive\.js")[^>]*><\/script>/;
      if (!entryPattern.test(withBarePaths)) {
        throw new Error("LifeDrive build did not contain the expected lifedrive.js module tag.");
      }
      // A domain bootstrap supplies getParam(); a direct node /entry response
      // supplies aid and ver in its URL. Both paths load the same MiMei object.
      return withBarePaths.replace(entryPattern, () => `<script>${leitherModuleLoader}</script>`);
    },
  };
}

function inlineLifeDriveStyle() {
  return {
    name: "lifedrive-inline-style",
    apply: "build" as const,
    async closeBundle() {
      const htmlPath = resolve(outputDirectory, "index.html");
      const stylePath = resolve(outputDirectory, "style.css");
      const [sourceHtml, sourceStyle, assets] = await Promise.all([
        readFile(htmlPath, "utf8"),
        readFile(stylePath, "utf8"),
        readdir(outputDirectory, { recursive: true, withFileTypes: true }),
      ]);
      const stylePattern = /<link[^>]*href="style\.css"[^>]*>/;
      if (!stylePattern.test(sourceHtml)) {
        throw new Error("LifeDrive build did not contain the expected style.css tag.");
      }
      const assetPaths = assets.filter(asset => asset.isFile() && /\.(?:js|wasm|css)$/.test(asset.name))
        .map(asset => resolve(asset.parentPath, asset.name)).sort();
      const hash = createHash("sha256").update(sourceHtml);
      for (const assetPath of assetPaths) hash.update(await readFile(assetPath));
      const build = hash.digest("hex").slice(0, 16);
      const html = sourceHtml.replace("__LEPAN_WEB_BUILD__", build).replace(
        stylePattern,
        () => `<style>${sourceStyle.replace(/<\/style/gi, "<\\/style")}</style>`,
      );
      await writeFile(htmlPath, html, "utf8");
      await unlink(stylePath);
    },
  };
}

function copyLifeDriveReleaseManifest() {
  return {
    name: "lifedrive-copy-release-manifest",
    apply: "build" as const,
    async closeBundle() {
      await copyFile(releaseManifest, resolve(outputDirectory, "lifedrive-release.json"));
      // Ship the decoder's redistribution notices beside its generated assets.
      const notices = await Promise.all([
        "@colorhythm/libraw-wasm/LICENSE",
        "@colorhythm/libraw-wasm/LibRaw/COPYRIGHT",
        "@colorhythm/libraw-wasm/LibRaw/LICENSE.CDDL",
        "typed-cstruct/LICENSE",
      ].map(async path => `${path}\n\n${await readFile(fileURLToPath(new URL(`./node_modules/${path}`, import.meta.url)), "utf8")}`));
      await writeFile(resolve(outputDirectory, "rawDecoderNotices.txt"),
        "RAW decoder: @colorhythm/libraw-wasm 1.1.0; LibRaw distributed under CDDL 1.0.\n" +
        "Corresponding source: https://github.com/colorhythm/libraw-wasm/tree/89397f29c2fc598c370d70879201f905ef74402a\n\n" + notices.join("\n\n"), "utf8");
    },
  };
}

// In development the browser has no Leither bootstrap, so leitherRuntime falls
// back to the dev-server origin as the node address. Proxying the Leither RPC
// and WebSocket paths makes that origin behave like a real node, and keeps the
// page on a secure origin so WebCrypto Ed25519 stays available.
const developmentNode = process.env.LIFEDRIVE_DEV_NODE || "http://127.0.0.1:4800";

export default defineConfig({
  plugins: [vue(), leitherEntryBootstrap(), inlineLifeDriveStyle(), copyLifeDriveReleaseManifest()],
  worker: {
    format: "es",
    rollupOptions: { output: { entryFileNames: "rawImageWorker.js", assetFileNames: "rawDecoderBinary.[ext]" } },
  },
  base: "./",
  server: {
    proxy: {
      "/webapi/": { target: developmentNode, changeOrigin: true },
      "/ws/": { target: developmentNode, changeOrigin: true, ws: true },
      "/mm/": { target: developmentNode, changeOrigin: true },
    },
  },
  // The hosted demo keeps generated assets in public/inoku. They are not part
  // of the native Leither app and collide with its MiMei entry names.
  publicDir: false,
  define: {
    "process.env.NODE_ENV": JSON.stringify("production"),
  },
  build: {
    // One stylesheet, inlined into index.html: a CSS file would share its stem with the JS chunk
    // it came from, and Leither names an object by that stem.
    cssCodeSplit: false,
    outDir: "dist/lifedrive-web",
    emptyOutDir: true,
    rollupOptions: {
      output: {
        entryFileNames: "lifedrive.js",
        // Leither names an application object by its file name without the extension, so two
        // files with one stem collide (index.html and index.css did). A chunk keeps the name
        // of its source, minus characters the node's short names may not take.
        chunkFileNames: (chunk) => `${chunk.name.replace(/[^A-Za-z0-9]/g, "")}.js`,
        assetFileNames: asset => asset.names.some(name => name.endsWith(".wasm")) ? "rawDecoderBinary.[ext]" : "[name].[ext]",
      },
    },
  },
});
