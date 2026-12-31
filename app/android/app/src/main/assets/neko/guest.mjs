// Only the private guest socket lives here. Android explicitly starts/stops
// the authenticated Rust Host. No TCP listener and no DSH owner URL in Dart.
import {registerHarness, peerProvider} from './bridge/harness.mjs'
import {installLending} from './bridge/lending.mjs'
import {lstat, unlink} from 'node:fs/promises'
import {fileURLToPath} from 'node:url'
import {join} from 'node:path'
import {homedir} from 'node:os'
export const name='neko-guest'
export const inject=['webServer','connection','connection.authentication']
export async function apply(ctx) {
  const path=fileURLToPath(new URL('./share.sock',import.meta.url))
  let lending
  const provider=peerProvider(ctx,{onLend:(peer,socket)=>lending?lending.stream(peer,socket):socket.destroy(),onPrompt:(peer,req)=>lending?.prompt(peer,req),onPeer:(peer,session)=>lending?.bind(peer,session)})
  // A missing optional tool source must not break local chat or Host sharing.
  try {
    const dir=join(process.env.DSH_HOME||join(homedir(),'.dsh'),'nekotunnel')
    lending=await installLending(ctx,dir)
  }catch{console.warn('NekoTunnel managed tools unavailable')}
  const close=async()=>{try{await provider.close()}finally{await lending?.close()}}
  try {
    // The engine has a single instance per private Android rootfs.
    if ((await lstat(path).catch(()=>null))?.isSocket()) await unlink(path)
    const sharing=await registerHarness({ipc:'scoped:'+path,provider})
    ctx.effect(()=>async()=>{try{await sharing.close()}finally{await close()}},'neko-guest')
  }catch{
    await close()
    console.warn('NekoTunnel sharing unavailable')
  }
}
