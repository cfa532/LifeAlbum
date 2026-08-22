import { createApp } from "vue";
import App from "./App.vue";
import "./styles.css";

const mountTarget = document.querySelector("#inoku-app, #app");

if (mountTarget) {
  createApp(App).mount(mountTarget);
}
