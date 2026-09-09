// Only a display-name counter is stored. Pairing keys remain ephemeral.
type BrowserNavigator = Navigator & {
  userAgentData?: { brands?: { brand: string }[]; platform?: string };
};

export function defaultBrowserName(): string {
  const client = navigator as BrowserNavigator;
  const ua = client.userAgent;
  const brands = client.userAgentData?.brands?.map(value => value.brand) ?? [];
  // Chromium browsers also advertise Chrome/Safari; check their own names first.
  const browser = /Edg(?:e|A|iOS)?\//.test(ua) || brands.includes("Microsoft Edge") ? "Edge"
    : /(?:OPR|Opera|OPiOS)\//.test(ua) || brands.includes("Opera") ? "Opera"
    : /SamsungBrowser\//.test(ua) ? "Samsung Internet"
    : /(?:Firefox|FxiOS)\//.test(ua) ? "Firefox"
    : /(?:Chrome|CriOS)\//.test(ua) || brands.includes("Google Chrome") ? "Chrome"
    : /Safari\//.test(ua) ? "Safari"
    : brands.includes("Chromium") ? "Chromium" : "Browser";
  const platform = `${client.userAgentData?.platform ?? ""} ${client.platform} ${ua}`;
  const machine = /iPad/.test(ua) || (/Mac/.test(platform) && client.maxTouchPoints > 1) ? "iPad"
    : /iPhone|iPod/.test(ua) ? "iPhone"
    : /Android/.test(platform) ? (/Mobile/.test(ua) ? "Android phone" : "Android tablet")
    : /CrOS|Chrome OS/.test(platform) ? "Chromebook"
    : /Mac/.test(platform) ? "Mac"
    : /Win/.test(platform) ? "Windows PC"
    : /Linux/.test(platform) ? "Linux PC" : "Computer";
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
