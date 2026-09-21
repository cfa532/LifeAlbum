import { t } from "./i18n";
// Only a display-name counter is stored. Pairing keys remain ephemeral.
type BrowserNavigator = Navigator & {
  userAgentData?: { brands?: { brand: string }[]; platform?: string };
};

export function defaultBrowserName(): string {
  const client = navigator as BrowserNavigator;
  const ua = client.userAgent;
  const brands = client.userAgentData?.brands?.map(value => value.brand) ?? [];
  // Chromium browsers also advertise Chrome/Safari; check their own names first.
  const browser = /Edg(?:e|A|iOS)?\//.test(ua) || brands.includes("Microsoft Edge") ? t("Edge")
    : /(?:OPR|Opera|OPiOS)\//.test(ua) || brands.includes("Opera") ? t("Opera")
    : /SamsungBrowser\//.test(ua) ? t("Samsung Internet")
    : /(?:Firefox|FxiOS)\//.test(ua) ? t("Firefox")
    : /(?:Chrome|CriOS)\//.test(ua) || brands.includes("Google Chrome") ? t("Chrome")
    : /Safari\//.test(ua) ? t("Safari")
    : brands.includes("Chromium") ? t("Chromium") : t("Browser");
  const platform = `${client.userAgentData?.platform ?? ""} ${client.platform} ${ua}`;
  const machine = /iPad/.test(ua) || (/Mac/.test(platform) && client.maxTouchPoints > 1) ? "iPad"
    : /iPhone|iPod/.test(ua) ? "iPhone"
    : /Android/.test(platform) ? (/Mobile/.test(ua) ? t("Android phone") : t("Android tablet"))
    : /CrOS|Chrome OS/.test(platform) ? t("Chromebook")
    : /Mac/.test(platform) ? t("Mac")
    : /Win/.test(platform) ? t("Windows PC")
    : /Linux/.test(platform) ? t("Linux PC") : t("Computer");
  const prefix = `${browser} ${machine}`;
  const storageKey = `lifedrive.browser-name-sequence:${prefix}`;
  let sequence = 1;
  try {
    const previous = Number(localStorage.getItem(storageKey));
    if (Number.isSafeInteger(previous) && previous > 0 && previous < Number.MAX_SAFE_INTEGER) sequence = previous + 1;
    localStorage.setItem(storageKey, String(sequence));
  } catch { /* Private browsing can deny storage; the node resolves duplicates. */ }
  return `${prefix} ${sequence}`;
}
