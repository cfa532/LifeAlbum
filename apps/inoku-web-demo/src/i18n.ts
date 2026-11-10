import { ref } from "vue";

export type AppLanguage = "en" | "zh-Hans" | "zh-Hant" | "ja";
// Only the language in use is fetched, as its own file from the node: each catalog is about
// 13 KB, and the other three would be loaded and never read. Every catalog carries every key,
// and a key is its own English text, so nothing needs the English one as a fallback.
const loaders: Record<AppLanguage, () => Promise<{ default: Record<string, string> }>> = {
  en: () => import("./locales/en.json"), "zh-Hans": () => import("./locales/zh-Hans.json"),
  "zh-Hant": () => import("./locales/zh-Hant.json"), ja: () => import("./locales/ja.json"),
};
let catalog: Record<string, string> = {};
function isAppLanguage(value: string): value is AppLanguage {
  return Object.prototype.hasOwnProperty.call(loaders, value);
}
export function supportedLanguage(tag: string): AppLanguage | undefined {
  const parts = tag.toLowerCase().replace(/_/g, "-").split("-");
  if (parts[0] === "en") return "en";
  if (parts[0] === "ja") return "ja";
  if (parts[0] !== "zh") return undefined;
  if (parts.includes("hant")) return "zh-Hant";
  if (parts.includes("hans")) return "zh-Hans";
  return parts.some(p => ["tw", "hk", "mo"].includes(p)) ? "zh-Hant" : "zh-Hans";
}
function initialLanguage(): AppLanguage {
  try { const saved = localStorage.getItem("ledrive.language"); if (saved && isAppLanguage(saved)) return saved; } catch {}
  // The Mainland entry defaults to Simplified Chinese, like the lepan.org.cn site;
  // an explicit choice in the language selector still wins and is remembered.
  if (window.location.hostname === "drive.lepan.org.cn") return "zh-Hans";
  for (const tag of navigator.languages ?? [navigator.language]) { const locale = supportedLanguage(tag); if (locale) return locale; }
  return "en";
}
export const language = ref<AppLanguage>(initialLanguage());
// The page loads its one catalog before it first shows a string (see main.ts).
export async function loadCatalog(): Promise<void> { catalog = (await loaders[language.value]()).default; }
export const languageOptions: { value: AppLanguage; label: string }[] = [
  { value: "en", label: "English" }, { value: "zh-Hans", label: "简体中文" },
  { value: "zh-Hant", label: "繁體中文" }, { value: "ja", label: "日本語" },
];
export function t(key: string, ...args: unknown[]): string {
  const text = catalog[key] ?? key;
  return text.replace(/\{(\d+)\}/g, (token, index) => Number(index) < args.length ? String(args[Number(index)] ?? "") : token);
}
export function setLanguage(value: string): void {
  if (!isAppLanguage(value)) return;
  try { localStorage.setItem("ledrive.language", value); } catch {}
  // Recreate cached labels and status text in the selected language as well.
  // The selector is shown only outside active transfers.
  location.reload();
}
export function applyDocumentLanguage(): void {
  document.documentElement.lang = language.value;
  document.title = t("LifeDrive");
  const description = document.querySelector('meta[name="description"]');
  description?.setAttribute("content", t("A private home for your files."));
}
