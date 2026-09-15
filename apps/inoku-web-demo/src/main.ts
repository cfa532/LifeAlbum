import { createApp } from "vue";
import App from "./App.vue";
import { useNode } from "./leitherRuntime";
import "./styles.css";

async function mount() {
 const target=document.querySelector("#inoku-app, #app");if(!target)return;
 target.textContent="Connecting to your LifeDrive…";
 // A recipient opens the sender's public share, even when this browser is
 // paired to a different household, so its node comes from the link.
 if(/^#share=[A-Za-z0-9_-]{22,64}$/.test(location.hash)){
  const node=new URLSearchParams(location.search).get("n");if(node)await useNode(node);
 }
 // One UI for every browser. It signs in only by being paired from the phone;
 // see householdClient.ts.
 createApp(App).mount(target);
}
void mount();
