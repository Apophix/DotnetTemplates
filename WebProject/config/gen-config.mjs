// Runs config/gen-config.cs for the web app's npm scripts (predev, prebuild).
//
// - Uses the dotnet that started this process when there is one (DOTNET_HOST_PATH, set under Aspire and
//   `dotnet run`), so the SDK matches global.json even when another dotnet comes first on PATH.
// - Retries a failure to start: two first runs of `dotnet run` at the same time (Aspire builds the API while
//   this runs) can fail on dotnet run's shared build cache. Exit code 2 means the YAML is wrong: no retry.
import { spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'

const script = fileURLToPath(new URL('./gen-config.cs', import.meta.url))
const dotnet = process.env.DOTNET_HOST_PATH || 'dotnet'
const attempts = 3

for (let attempt = 1; attempt <= attempts; attempt++) {
  const result = spawnSync(dotnet, ['run', '--file', script], { stdio: 'inherit' })
  if (result.error) {
    console.error(`gen-config: could not start ${dotnet}: ${result.error.message}`)
    process.exit(1)
  }
  if (result.status === 0) process.exit(0)
  if (result.status === 2 || attempt === attempts) process.exit(result.status ?? 1)
  console.error(`gen-config: attempt ${attempt} failed (exit ${result.status}), retrying`)
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1500)
}
