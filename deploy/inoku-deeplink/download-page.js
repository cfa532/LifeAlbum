const languages = [
  ["en", "English"],
  ["zh-Hans", "简体中文"],
  ["zh-Hant", "繁體中文"],
  ["ja", "日本語"],
];

const translations = {
  en: {
    title: "Download LePan", brand: "LePan · 乐盘", language: "Language", systemLanguage: "System language",
    intro: "Choose the setup package for the computer that will store your files.",
    windows: "Windows x64", windowsDetail: "Windows 10, Windows 11, or Windows Server",
    silicon: "Mac with Apple silicon", siliconDetail: "M1, M2, M3, M4, or newer",
    intel: "Mac with an Intel processor", intelDetail: "Intel-based Mac computers",
    latest: "These links always download the latest published LePan installer.",
  },
  "zh-Hans": {
    title: "下载乐盘", brand: "乐盘 · LePan", language: "语言", systemLanguage: "跟随系统",
    intro: "请为用于存储文件的电脑选择合适的安装包。",
    windows: "Windows x64", windowsDetail: "适用于 Windows 10、Windows 11 或 Windows Server",
    silicon: "搭载 Apple 芯片的 Mac", siliconDetail: "适用于 M1、M2、M3、M4 或更新的芯片",
    intel: "搭载 Intel 处理器的 Mac", intelDetail: "适用于 Intel 芯片的 Mac 电脑",
    latest: "这些链接始终提供最新发布的乐盘安装包。",
  },
  "zh-Hant": {
    title: "下載樂盤", brand: "樂盤 · LePan", language: "語言", systemLanguage: "跟隨系統",
    intro: "請為用於儲存檔案的電腦選擇合適的安裝套件。",
    windows: "Windows x64", windowsDetail: "適用於 Windows 10、Windows 11 或 Windows Server",
    silicon: "配備 Apple 晶片的 Mac", siliconDetail: "適用於 M1、M2、M3、M4 或更新的晶片",
    intel: "配備 Intel 處理器的 Mac", intelDetail: "適用於 Intel 晶片的 Mac 電腦",
    latest: "這些連結一律提供最新發佈的樂盤安裝套件。",
  },
  ja: {
    title: "LePan をダウンロード", brand: "LePan · 乐盘", language: "言語", systemLanguage: "システムの言語",
    intro: "ファイルを保存するパソコンに合ったインストーラーを選んでください。",
    windows: "Windows x64", windowsDetail: "Windows 10、Windows 11、Windows Server に対応",
    silicon: "Apple シリコン搭載の Mac", siliconDetail: "M1、M2、M3、M4 以降のチップに対応",
    intel: "Intel プロセッサ搭載の Mac", intelDetail: "Intel 搭載の Mac に対応",
    latest: "各リンクから、公開されている最新の LePan インストーラーをダウンロードできます。",
  },
};

function supportedLanguage(tag) {
  const parts = tag.toLowerCase().replace(/_/g, "-").split("-");
  if (parts[0] === "en" || parts[0] === "ja") return parts[0];
  if (parts[0] !== "zh") return undefined;
  if (parts.includes("hant")) return "zh-Hant";
  if (parts.includes("hans")) return "zh-Hans";
  return parts.some(part => ["tw", "hk", "mo"].includes(part)) ? "zh-Hant" : "zh-Hans";
}

export function downloadLanguage(request) {
  const preferred = (request.headers.get("Accept-Language") || "").split(",").map(value => {
    const [tag, ...parameters] = value.trim().split(";");
    const quality = parameters.map(parameter => parameter.trim()).find(parameter => parameter.startsWith("q="));
    return { tag, quality: quality === undefined ? 1 : Number(quality.slice(2)) };
  }).filter(value => value.quality > 0 && value.quality <= 1).sort((a, b) => b.quality - a.quality);
  for (const { tag } of preferred) {
    const language = supportedLanguage(tag);
    if (language) return language;
  }
  return "en";
}

const windowsIcon = `<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path fill="currentColor" d="M2 4.5 10.5 3.3v8H2zm10-1.4L22 1.7v9.6H12zM2 12.8h8.5v8L2 19.6zm10 0h10v9.5L12 21z"/></svg>`;
const appleIcon = `<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path fill="currentColor" d="M17.05 12.54c.03 3.09 2.71 4.12 2.74 4.13-.02.07-.43 1.47-1.41 2.91-.85 1.24-1.73 2.48-3.12 2.5-1.36.03-1.8-.81-3.36-.81-1.55 0-2.04.79-3.33.84-1.34.05-2.36-1.34-3.21-2.58-1.75-2.54-3.09-7.18-1.3-10.31a5 5 0 0 1 4.23-2.56c1.32-.03 2.57.89 3.37.89.8 0 2.31-1.1 3.89-.94.66.03 2.51.27 3.7 2.02-.1.06-2.21 1.28-2.2 3.91zM14.49 4.97c.71-.86 1.19-2.06 1.06-3.25-1.02.04-2.26.68-3 1.54-.65.75-1.23 1.96-1.08 3.11 1.14.09 2.3-.58 3.02-1.4z"/></svg>`;

export function installerLandingPage(language) {
  const t = translations[language];
  const languageOptions = languages.map(([value, label]) => `<option value="${value}" lang="${value}">${label}</option>`).join("");
  return `<!doctype html>
<html lang="${language}"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${t.title}</title><meta name="description" content="${t.intro}"><link rel="icon" href="/download/app-icon.png"><script defer src="/download/language.js"></script>
<style>
:root{color-scheme:light;--ink:#20302b;--muted:#626c66;--paper:#f5f3ed;--surface:#fffefa;--accent:#d9684a;--line:#e3dfd6}
*{box-sizing:border-box}body{margin:0;min-height:100vh;padding:0 0 32px;color:var(--ink);font:17px/1.55 "Avenir Next",Avenir,Inter,ui-sans-serif,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;background:var(--paper)}
main{width:calc(100% - 32px);max-width:40rem;margin:24px auto 0;padding:30px;border:1px solid var(--line);border-radius:22px;background:var(--surface);box-shadow:0 18px 50px rgba(48,50,43,.09)}
.card-toolbar{display:flex;justify-content:flex-end;margin-bottom:14px}.language-picker{position:relative;display:flex;align-items:center;justify-content:center;gap:6px;width:58px;height:44px;border-radius:10px;color:var(--muted)}.language-picker:hover{background:#e8eee9;color:var(--ink)}.language-picker:focus-within{outline:3px solid var(--accent);outline-offset:3px}.language-picker svg{width:20px;height:20px;flex:none;pointer-events:none}.language-picker .chevron{width:14px;height:14px}.language-picker select{position:absolute;inset:0;width:100%;height:100%;opacity:0;cursor:pointer;font:inherit}
.title-row{display:flex;align-items:center;gap:16px}.app-icon{width:64px;height:64px;flex:none;border-radius:16px}.brand{margin:0 0 5px;font-size:14px}
h1{margin:0;font-size:clamp(26px,6vw,40px);letter-spacing:-.8px;line-height:1.2;word-break:keep-all;overflow-wrap:anywhere}p{color:var(--muted)}ul{display:grid;gap:12px;margin:26px 0;padding:0;list-style:none}
.download{display:flex;align-items:center;gap:16px;padding:18px;border:1px solid var(--line);border-radius:12px;color:var(--ink);font-weight:650;text-decoration:none;background:#fff}.download:hover{border-color:var(--accent);background:#fdfaf5}.platform-icon{display:grid;place-items:center;width:44px;height:44px;flex:none;border-radius:10px;background:#f1f3ef}.platform-icon svg{width:26px;height:26px}.windows{color:#086bb5}.download-copy{min-width:0;overflow-wrap:anywhere}small{display:block;margin-top:4px;color:var(--muted);font-size:14px;font-weight:400}a:focus-visible,select:focus-visible{outline:3px solid var(--accent);outline-offset:3px}.note{margin-bottom:0}
@media(max-width:420px){main{margin-top:12px;padding:22px 18px}.title-row{gap:12px}.app-icon{width:52px;height:52px;border-radius:13px}.download{padding:15px 12px;gap:12px}}
</style></head><body>
<main><header class="card-toolbar"><div class="language-picker"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" aria-hidden="true" focusable="false"><circle cx="12" cy="12" r="9"/><ellipse cx="12" cy="12" rx="4" ry="9"/><path d="M3 12h18"/></svg><svg class="chevron" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.6" aria-hidden="true" focusable="false"><path d="m4 6 4 4 4-4"/></svg><select id="language-picker" aria-label="${t.language}" disabled><option value="auto" data-i18n="systemLanguage">${t.systemLanguage}</option>${languageOptions}</select></div></header>
<div class="title-row"><img class="app-icon" src="/download/app-icon.png" alt="" width="64" height="64"><div><p class="brand" data-i18n="brand">${t.brand}</p><h1 data-i18n="title">${t.title}</h1></div></div>
<p data-i18n="intro">${t.intro}</p><ul>
<li><a class="download" href="/download/LePan-Setup-windows-x64.exe"><span class="platform-icon windows">${windowsIcon}</span><span class="download-copy"><span data-i18n="windows">${t.windows}</span><small data-i18n="windowsDetail">${t.windowsDetail}</small></span></a></li>
<li><a class="download" href="/download/LePan-Setup-macos-arm64.pkg"><span class="platform-icon">${appleIcon}</span><span class="download-copy"><span data-i18n="silicon">${t.silicon}</span><small data-i18n="siliconDetail">${t.siliconDetail}</small></span></a></li>
<li><a class="download" href="/download/LePan-Setup-macos-x64.pkg"><span class="platform-icon">${appleIcon}</span><span class="download-copy"><span data-i18n="intel">${t.intel}</span><small data-i18n="intelDetail">${t.intelDetail}</small></span></a></li>
</ul><p class="note"><small data-i18n="latest">${t.latest}</small></p></main></body></html>`;
}

// Served as a same-origin script so the page keeps a restrictive script policy.
export const installerLanguageScript = `(() => {
  const translations = ${JSON.stringify(translations)};
  const supportedLanguage = ${supportedLanguage.toString()};
  const picker = document.getElementById("language-picker");
  const preferenceKey = "lepan.download.language";
  let preference = "auto";
  try {
    const saved = localStorage.getItem(preferenceKey);
    if (Object.prototype.hasOwnProperty.call(translations, saved)) preference = saved;
  } catch {}
  function applyLanguage() {
    const systemLanguage = (navigator.languages?.length ? navigator.languages : [navigator.language || "en"])
      .map(supportedLanguage).find(Boolean) || "en";
    const language = preference === "auto" ? systemLanguage : preference;
    const t = translations[language];
    document.documentElement.lang = language;
    document.title = t.title;
    document.querySelector('meta[name="description"]').content = t.intro;
    document.querySelectorAll("[data-i18n]").forEach(element => {
      element.textContent = t[element.dataset.i18n];
    });
    picker.setAttribute("aria-label", t.language);
    picker.value = preference;
  }
  picker.addEventListener("change", () => {
    preference = picker.value;
    try {
      if (preference === "auto") localStorage.removeItem(preferenceKey);
      else localStorage.setItem(preferenceKey, preference);
    } catch {}
    applyLanguage();
  });
  window.addEventListener("languagechange", applyLanguage);
  applyLanguage();
  picker.disabled = false;
})();`;
