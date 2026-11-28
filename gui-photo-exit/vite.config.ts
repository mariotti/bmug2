import { defineConfig } from "vite";
// @ts-expect-error type error without @types/node package
import process from "node:process";
const host = process.env.TAURI_DEV_HOST;

// Mirrors gui/vite.config.ts; different dev port (1421) because the
// two Tauri apps may run side by side during development.
export default defineConfig(() => ({
  test: {
    environment: "jsdom",
    setupFiles: ["./src/test-setup.ts"],
  },

  clearScreen: false,
  server: {
    port: 1421,
    strictPort: true,
    host: host || false,
    hmr: host
      ? {
          protocol: "ws",
          host,
          port: 1422,
        }
      : undefined,
    watch: {
      ignored: ["**/src-tauri/**"],
    },
  },
}));
