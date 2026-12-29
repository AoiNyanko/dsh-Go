// Run against the exact source used to build libnekotunnel.so.
import {readFile, writeFile} from 'node:fs/promises'
import {resolve} from 'node:path'
import {fileURLToPath} from 'node:url'

const [source, mode] = process.argv.slice(2)
if (!source || (mode && mode !== '--check')) throw Error('Usage: node tooling/aoi/sync-neko-bridge.mjs <NekoTunnel> [--check]')
const assets = fileURLToPath(new URL('../../app/android/app/src/main/assets/neko/', import.meta.url))
for (const path of ['sdk.mjs','bridge/harness.mjs','bridge/lending.mjs','bridge/network.mjs','bridge/settings-client.js']) {
  const target = resolve(assets,path)
  const data = (await readFile(resolve(source,path),'utf8')).replaceAll('\r\n','\n')
  if (mode === '--check') {
    if ((await readFile(target,'utf8')).replaceAll('\r\n','\n') !== data) throw Error('Stale Android NekoTunnel asset: '+path)
  } else await writeFile(target,data)
}
