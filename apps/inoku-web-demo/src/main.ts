import { createApp } from "vue";
import App from "./App.vue";
import HouseholdApp from "./HouseholdApp.vue";
import "./styles.css";

const mountTarget = document.querySelector("#inoku-app, #app");

if (mountTarget) {
  const household = new URLSearchParams(location.search).get("household") === "1";
  createApp(household ? HouseholdApp : App).mount(mountTarget);
}
