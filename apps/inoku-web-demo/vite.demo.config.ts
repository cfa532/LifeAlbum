import vue from "@vitejs/plugin-vue";
import { defineConfig } from "vite";

export default defineConfig({
  plugins: [vue()],
  publicDir: false,
  define: {
    "process.env.NODE_ENV": JSON.stringify("production"),
    "import.meta.env.VITE_INOKU_DEMO": JSON.stringify("true"),
  },
  build: {
    outDir: "public/inoku",
    emptyOutDir: true,
    lib: {
      entry: "src/main.ts",
      formats: ["es"],
      fileName: () => "inoku.js",
    },
    rollupOptions: {
      output: {
        assetFileNames: "inoku.[ext]",
      },
    },
  },
});
