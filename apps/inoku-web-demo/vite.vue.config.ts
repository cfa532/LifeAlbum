import vue from "@vitejs/plugin-vue";
import { defineConfig } from "vite";

export default defineConfig({
  plugins: [vue()],
  base: "./",
  define: {
    "process.env.NODE_ENV": JSON.stringify("production"),
  },
  build: {
    outDir: "dist/lifedrive-web",
    emptyOutDir: true,
    rollupOptions: {
      output: {
        entryFileNames: "web/lifedrive.js",
        chunkFileNames: "web/[name].js",
        assetFileNames: "web/[name].[ext]",
      },
    },
  },
});
