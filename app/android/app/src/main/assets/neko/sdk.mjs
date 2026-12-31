// Node applications can own a child process or attach to an existing local client.
import {spawn} from 'node:child_process'
import {createConnection,createServer} from 'node:net'
import {lstat,unlink,mkdtemp,rm,chmod} from 'node:fs/promises'
import {tmpdir} from 'node:os'
import {dirname,join} from 'node:path'
import {fileURLToPath} from 'node:url'
import {existsSync} from 'node:fs'
import {once} from 'node:events'
import {randomUUID} from 'node:crypto'
import {createInterface} from 'node:readline'
import {createRequire} from 'node:module'
import {serverConfig} from './bridge/network.mjs'
export {serverConfig,invitation,parseInvite} from './bridge/network.mjs'

const windows = process.platform === 'win32'
export function nativeAddonPath(){
  const single=fileURLToPath(new URL('./bin/nekotunnel.node',import.meta.url))
  return existsSync(single)?single:fileURLToPath(new URL('./bin/'+process.platform+'-'+process.arch+'.node',import.meta.url))
}

// The embedded Host owns locale selection. Standalone JS and Android guests
// can run without a Node addon, so keep a locale fallback for those profiles.
function detectLogLanguage(){
  const addon=nativeAddonPath()
  if(existsSync(addon)){
    try{
      const language=createRequire(import.meta.url)(addon).logLanguage?.()
      if(language)return language
    }catch{} // A broken binding must not prevent the startup diagnostic.
  }
  const env=process.env
  const tag=env.NEKO_LOG_LANG?.trim() || (windows ? Intl.DateTimeFormat().resolvedOptions().locale :
    [env.LC_ALL,env.LC_MESSAGES,env.LANG].find(value=>value?.trim()))
  return tag?.trim().split(/[-_.@:]/,1)[0].toLowerCase() || 'en'
}
let language
export function logText(en,zh,ja,ko){
  language??=detectLogLanguage()
  switch(language){
    case 'zh':return zh
    case 'ja':return ja
    case 'ko':return ko
    default:return en
  }
}
const basename = windows ? 'nekotunnel.exe' : 'nekotunnel'
export function runtimePath() {
  if (process.env.NEKO_RUNTIME) return process.env.NEKO_RUNTIME
  for (const folder of ['bin','target/release','target/debug']) {
    const p=fileURLToPath(new URL('./'+folder+'/'+basename,import.meta.url))
    if(existsSync(p))return p
  }
  return basename
}
export function openStream(ipc,service) {
  if(!/^[\w.-]{1,96}$/.test(service)) throw Error('invalid service name')
  return new Promise((resolve,reject)=>{
    const s=createConnection(ipc)
    let prefix=Buffer.alloc(0)
    const finish=(err)=>{
      clearTimeout(timer)
      s.off('error',finish).off('close',closed).off('data',read)
      if(err){s.destroy();reject(err)}
      else resolve(s)
    }
    const closed=()=>finish(Error('channel closed during open'))
    const timer=setTimeout(()=>finish(Error('open timeout')),10000)
    function read(b){
      const data=prefix.length?Buffer.concat([prefix,b]):b
      const n=data.indexOf(10)
      if(n<0 && data.length<16){prefix=data;return}
      if(n!==2 || data.toString('ascii',0,n)!=='OK')return finish(Error('service refused'))
      s.pause()
      if(data.length>n+1)s.unshift(data.subarray(n+1))
      finish()
    }
    s.on('error',finish).once('close',closed).on('data',read)
    s.once('connect',()=>s.write(service+'\n'))
  })
}
export function attach(ipc) {
  return {ipc,open:name=>openStream(ipc,name)}
}
async function launch({config,bin=runtimePath(),otp,signal,onStatus},args,password) {
  if(signal?.aborted)throw signal.reason
  const env={...process.env}
  delete env.NEKO_PASSWORD
  delete env.NEKO_OTP
  if(otp)env.NEKO_OTP=otp
  const child=spawn(bin,['--config',config,...args],{env,windowsHide:true,stdio:'pipe'})
  let ownerDisconnected=false
  const done=new Promise(resolve=>{
    child.once('error',e=>resolve({error:e}))
    // Wait for stdout to drain before classifying a deliberate Host close.
    child.once('close',(code,sig)=>resolve({code,sig,ownerDisconnected}))
  })
  const kill=()=>{if(child.exitCode===null)child.kill()}
  signal?.addEventListener('abort',kill,{once:true})
  process.once('exit',kill)
  done.then(()=>{process.off('exit',kill);signal?.removeEventListener('abort',kill)})
  child.stdin.on('error',()=>kill())
  child.stdin.end(password?password+'\n':'')
  let error=''
  createInterface({input:child.stderr}).on('line',line=>{
    error=line
    onStatus?.(line)
  })
  const output=createInterface({input:child.stdout})
  output.on('line',line=>{if(line==='CLOSED owner')ownerDisconnected=true})
  const expected=args[0]==='serve'?'READY registered':'READY ipc'
  const ready=new Promise(resolve=>output.on('line',line=>{if(line===expected)resolve()}))
  const wait=args.includes('--request-approval')?110000:45000
  let timer
  try{
    await Promise.race([ready,done.then(r=>{throw r.error??Error(error||'runtime exited')}),
      new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('runtime startup timed out')),wait)})])
  }catch(e){kill();await done;signal?.throwIfAborted();throw e}finally{clearTimeout(timer)}
  return {done,close:async()=>{kill();await done}}
}
export async function connect(options) {
  const {peer,password,route='auto'}=options
  if(!/^[A-Za-z0-9_-]{1,64}$/.test(peer)||typeof password!=='string'||/[\r\n]/.test(password))throw Error('invalid peer or password')
  const dir=windows?null:await mkdtemp(join(tmpdir(),'neko-'))
  const ipc=windows?'\\\\.\\pipe\\neko-'+randomUUID():join(dir,'client.sock')
  const clean=()=>dir?rm(dir,{recursive:true,force:true}):Promise.resolve()
  try{
    const args=['connect',peer,'--ipc',ipc,'--route',route]
    if(password==='')args.push('--request-approval')
    const child=await launch(options,args,password)
    const done=child.done.finally(clean)
    return {...attach(ipc),done,close:async()=>{await child.close();await done}}
  }catch(e){await clean();throw e}
}
export function serve(options){return launch(options,['serve'])}

// Explicit update of an existing CLI profile before connect()/serve(). The
// runtime owns the identity and ACLs; never copy their private fields into JS.
export async function configureServer({config,bin=runtimePath()},network){
  if(!config)throw Error('missing profile path')
  const value=serverConfig(network)
  const child=spawn(bin,['--config',config,'import-server'],{windowsHide:true,stdio:['pipe','ignore','ignore']})
  const done=once(child,'close')
  child.stdin.on('error',()=>child.kill())
  child.stdin.end(JSON.stringify(value))
  const [code]=await done
  if(code!==0)throw Error('Failed to update NekoTunnel server settings')
  return value
}

// A delegated connection can never query the Host secret or change delegates.
// The Host rechecks the session grant at the point of each decision.
export async function requests(session,cmd='list',id){
  if(!['approve','deny','list'].includes(cmd)||
     (cmd!=='list'&&(!Number.isSafeInteger(id)||id<=0)))throw Error('invalid approval request')
  const socket=await session.open('nekotunnel.admin')
  const timer=setTimeout(()=>socket.destroy(Error('approval reply timeout')),6000)
  try{
    socket.write(JSON.stringify(cmd==='list'?{cmd}:{cmd,id})+'\n')
    let line=''
    socket.setEncoding('utf8')
    for await(const part of socket){
      line+=part
      if(line.length>256*1024)throw Error('oversized approval reply')
      if(line.includes('\n')){
        const reply=JSON.parse(line.trim())
        if(reply?.ok!==true)throw Error(reply?.error??'request denied')
        return reply
      }
    }
    throw Error('approval stream closed')
  }finally{clearTimeout(timer);socket.destroy()}
}

// The endpoint must be registered on the host and in its per-controller grant.
// Recover only a refused, unchanged socket inside our private profile.
export async function listenLocal(server,ipc){
  const listen=async()=>{server.listen(ipc);await once(server,'listening')}
  try{return await listen()}catch(error){
    if(error.code!=='EADDRINUSE'||process.platform==='win32'||!ipc.startsWith('/'))throw error
    const dir=await lstat(dirname(ipc)),old=await lstat(ipc)
    if(!dir.isDirectory()||dir.uid!==process.getuid()||(dir.mode&0o077)||
       !old.isSocket()||old.uid!==process.getuid())throw error
    const probe=createConnection(ipc)
    try{
      await once(probe,'connect',{signal:AbortSignal.timeout(1000)})
      throw error
    }catch(e){if(e.code!=='ECONNREFUSED')throw error}
    finally{probe.destroy()}
    const now=await lstat(ipc)
    if(!now.isSocket()||old.dev!==now.dev||old.ino!==now.ino||old.ctimeMs!==now.ctimeMs)throw error
    await unlink(ipc)
    await listen()
  }
}
export async function register(ipc,handler){
  const sockets=new Set()
  const server=createServer({allowHalfOpen:true},s=>{
    sockets.add(s)
    s.once('close',()=>sockets.delete(s))
    s.on('error',()=>s.destroy())
    Promise.resolve().then(()=>handler(s)).catch(e=>s.destroy(e))
  })
  await listenLocal(server,ipc)
  if(!windows)await chmod(ipc,0o600)
  return {close:async()=>{for(const s of sockets)s.destroy();await new Promise(resolve=>server.close(resolve))}}
}

// Local preamble from an authenticated NekoTunnel host. Acknowledgement
// gates delivery of remote bytes, so protocol data cannot spoof this header.
export function registerScoped(ipc,handler){
  if(!ipc.startsWith('scoped:'))throw Error('use scoped: IPC for per-session context')
  return register(ipc.slice(7),async socket=>{
    const timer=setTimeout(()=>socket.destroy(),8000)
    try{
      let line=''
      for await (const buf of socket.iterator({destroyOnReturn:false})){
        line+=buf.toString('latin1')
        if(line.length>128)throw Error('invalid context')
        if(line.endsWith('\n'))break
      }
      const m=/^NEKO\/1 ([0-9a-f-]{36}) ([A-Za-z0-9+/]{43}=)\n$/.exec(line)
      if(!m)throw Error('missing session context')
      socket.pause()
      await handler(socket,{sessionId:m[1],publicKey:m[2]})
      if(!socket.destroyed)socket.write('OK\n')
    }finally{clearTimeout(timer)}
  })
}
