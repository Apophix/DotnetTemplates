import { URL, fileURLToPath } from 'node:url'
import { defineConfig } from 'vite'
import { devtools } from '@tanstack/devtools-vite'
import { tanstackStart } from '@tanstack/react-start/plugin/vite'
import viteReact from '@vitejs/plugin-react'

import tailwindcss from '@tailwindcss/vite'

const config = defineConfig({
  server: {
    port: Number(process.env['PORT'] ?? 5173),
    strictPort: true,
  },
  resolve: {
    // Vite resolves the "paths" in tsconfig.json itself (replaces vite-tsconfig-paths).
    tsconfigPaths: true,
    alias: {
      '@': fileURLToPath(new URL('./src', import.meta.url)),
    },
  },
  plugins: [
    devtools(),
    tailwindcss(),
    tanstackStart({ 
		spa: { 
			enabled: true
		}
	}),
    viteReact(),
  ],
})

export default config
