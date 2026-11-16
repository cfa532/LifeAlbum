import { t, applyDocumentLanguage, loadCatalog } from "./i18n";
import { createApp } from "vue";
import App from "./App.vue";
import { startOpenTrace } from "./openTrace";
import "./styles.css";
import brandIcon from "./assets/ledrive-icon.png?inline";
import { sharedDownloadFromHash, sharedDownloadHref } from "./sharedDownload";

async function mount() {
 const sharedDownload=sharedDownloadFromHash(location.hash);
 const sharedHref=sharedDownload?sharedDownloadHref(new URL(location.href),sharedDownload):"";
 if(sharedHref)history.replaceState(null,"",location.pathname+location.search);
 await loadCatalog();
 applyDocumentLanguage();
 const target=document.querySelector("#inoku-app, #app");if(!target)return;
 // Embed the icon so both domain bootstraps and direct Leither entry URLs
 // display it without resolving a separate asset against the wrong origin.
 const favicon=document.querySelector<HTMLLinkElement>('link[rel="icon"]')??document.createElement("link");
 favicon.rel="icon";favicon.type="image/png";favicon.href=brandIcon;
 document.head.appendChild(favicon);
 if(sharedDownload&&sharedHref){
  // A share viewer on another origin sent the visitor here, to the sender
  // node's own page, so the browser saves the shared file under its name
  // straight from the node (sharedDownload.ts).
  const backdrop=document.createElement("main");
  backdrop.className="modal-backdrop";
  const card=document.createElement("section");
  card.className="modal-card small-modal";
  const link=document.createElement("a");
  link.className="primary-button";
  link.href=sharedHref;
  link.download=sharedDownload.name;
  link.referrerPolicy="no-referrer";
  link.textContent=t("Download");
  card.append(link);
  backdrop.append(card);
  target.replaceChildren(backdrop);
  link.click();
  return;
 }
 target.textContent=t("Connecting to your LifeDrive…");
 // A recipient opens the sender's public share, even when this browser is
 // paired to a different household, so its node comes from the link.
 if(/^#share=[A-Za-z0-9_-]{22,64}$/.test(location.hash))startOpenTrace();
 // One UI for every browser. It signs in only by being paired from the phone;
 // see householdClient.ts.
 createApp(App).mount(target);
}
void mount();
