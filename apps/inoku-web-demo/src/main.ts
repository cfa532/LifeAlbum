import { createApp } from "vue";
import App from "./App.vue";
import HouseholdApp from "./HouseholdApp.vue";
import { useNode, nodeUrl } from "./leitherRuntime";
import { runPublic } from "./leitherClient";
import "./styles.css";

async function mount() {
 const target=document.querySelector("#inoku-app, #app");if(!target)return;
 target.textContent="Connecting to your LifeDrive…";
 const query=new URLSearchParams(location.search);
 // A recipient opens the sender's public share, even when this browser is
 // paired to a different household. Never replace it with the household UI.
 if(/^#share=[A-Za-z0-9_-]{22,64}$/.test(location.hash)){
  const node=query.get("n");if(node)await useNode(node);
  createApp(App).mount(target);return;
 }
 let household=query.get("household")==="1";
 if(!household){
  try {
   const node=query.get("n");if(node)await useNode(node);
   if(nodeUrl())household=(await runPublic<{household_active?:boolean}>("health")).household_active===true;
  } catch { /* The existing sign-in screen reports discovery failures. */ }
 }
 createApp(household?HouseholdApp:App).mount(target);
}
void mount();
