import { t, applyDocumentLanguage, loadCatalog } from "./i18n";
import { createApp } from "vue";
import App from "./App.vue";
import { nodeUrl, useNode } from "./leitherRuntime";
import { hideOpenTrace, startOpenTrace, traceStep } from "./openTrace";
import "./styles.css";
import brandIcon from "./assets/ledrive-icon.png?inline";

async function mount() {
 await loadCatalog();
 applyDocumentLanguage();
 const target=document.querySelector("#inoku-app, #app");if(!target)return;
 // Embed the icon so both domain bootstraps and direct Leither entry URLs
 // display it without resolving a separate asset against the wrong origin.
 const favicon=document.querySelector<HTMLLinkElement>('link[rel="icon"]')??document.createElement("link");
 favicon.rel="icon";favicon.type="image/png";favicon.href=brandIcon;
 document.head.appendChild(favicon);
 target.textContent=t("Connecting to your LifeDrive…");
 // A recipient opens the sender's public share, even when this browser is
 // paired to a different household, so its node comes from the link.
 if(/^#share=[A-Za-z0-9_-]{22,64}$/.test(location.hash)){
  startOpenTrace();
  const node=new URLSearchParams(location.search).get("n");
  if(node){const began=performance.now();await useNode(node);traceStep("node lookup",began);if(nodeUrl())hideOpenTrace()}
 }
 // One UI for every browser. It signs in only by being paired from the phone;
 // see householdClient.ts.
 createApp(App).mount(target);
}
void mount();
