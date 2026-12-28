// Only the private guest socket lives here. Android explicitly starts/stops
// the authenticated Rust Host. No TCP listener and no DSH owner URL in Dart.
import {registerHarness, peerProvider} from './bridge/harness.mjs'
import {lstat, unlink} from 'node:fs/promises'
import {fileURLToPath} from 'node:url'
export const name='neko-guest'
export const inject=['webServer','connection','connection.authentication']
export async function apply(ctx) {
  const path=fileURLToPath(new URL('./share.sock',import.meta.url))
  const provider=peerProvider(ctx)
  try {
    // The engine has a single instance per private Android rootfs.
    if ((await lstat(path).catch(()=>null))?.isSocket()) await unlink(path)
    const sharing=await registerHarness({ipc:'scoped:'+path,provider})
    ctx.effect(()=>async()=>{try{await sharing.close()}finally{await provider.close()}},'neko-guest')
  }catch{
    await provider.close()
    console.warn('NekoTunnel sharing unavailable')
  }
}
