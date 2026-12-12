import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { defineConfig, type Plugin } from 'vite';
import preact from '@preact/preset-vite';
import { buildManifest, type BrowserTarget } from './src/manifest.base';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const target: BrowserTarget = process.env.TARGET === 'firefox' ? 'firefox' : 'chromium';
const outDir = path.resolve(__dirname, 'dist', target);

function manifestPlugin(browser: BrowserTarget): Plugin {
  return {
    name: 'omarchy-mihomo-manifest',
    closeBundle() {
      const manifest = buildManifest(browser);
      fs.mkdirSync(outDir, { recursive: true });
      fs.writeFileSync(
        path.join(outDir, 'manifest.json'),
        JSON.stringify(manifest, null, 2) + '\n',
        'utf8'
      );
    },
  };
}

export default defineConfig({
  base: './',
  plugins: [preact(), manifestPlugin(target)],
  publicDir: 'public',
  build: {
    outDir,
    emptyOutDir: true,
    sourcemap: false,
    target: 'es2022',
    rollupOptions: {
      input: {
        popup: path.resolve(__dirname, 'src/popup/index.html'),
        panel: path.resolve(__dirname, 'src/popup/panel.html'),
        background: path.resolve(__dirname, 'src/background/index.ts'),
      },
      output: {
        entryFileNames: (chunk) =>
          chunk.name === 'background' ? 'background.js' : 'assets/[name].js',
        chunkFileNames: 'assets/[name]-[hash].js',
        assetFileNames: 'assets/[name][extname]',
      },
    },
  },
});
