// The Host keeps its launch token and authority-bound cookie. Only an explicitly
// granted full-control service may reach this socket. No remote address headers
// or upstream credentials are accepted from HTTP callers.
import http from 'node:http'
import {randomBytes} from 'node:crypto'
import {once} from 'node:events'
import {registerScoped} from '../sdk.mjs'
import {readFile,realpath} from 'node:fs/promises'
import {extname,resolve,sep} from 'node:path'

function forward({request:req, response:res, socket, head},target){
  const fail=(error)=>{if(process.env.NEKO_DEBUG)console.warn('proxy failed',error?.code??error?.message??'denied');if(socket) socket.destroy();else if(res.headersSent)res.destroy();else res.writeHead(502).end()}
  if(!/^\/(?!\/)/.test(req.url) || req.method==='CONNECT') return fail()
  // The browser may never request another login or open a raw API peer.
  if(target.cookie) {
    const u=new URL('http://localhost'+req.url)
    if(u.searchParams.has('token')||u.pathname==='/api/connect')return fail()
    if(target.staticPage&&!socket&&target.staticPage(req,res,u,fail))return
  }
  const headers={...req.headers,host:target.host}
  // Harness validates the OAuth callback against the window's original loopback
  // authority, including its random port. All other requests use the Host origin.
  if(req.method==='GET'&&req.url.startsWith('/oauth/callback?')&&/^127\.0\.0\.1:\d{1,5}$/.test(req.headers.host)){
    headers.host=req.headers.host
  }
  for(const k of Object.keys(headers)){
    if(['cookie','authorization','proxy-authorization','forwarded','proxy-connection','referer','connection','upgrade','sec-fetch-site','x-neko-session'].includes(k)||k.startsWith('x-forwarded-'))delete headers[k]
  }
  if(target.cookie)headers.cookie=target.cookie
  if(headers.origin)headers.origin='http://'+target.host
  if(socket){headers.connection='Upgrade';headers.upgrade='websocket'}
  const proxy=http.request({method:req.method,path:req.url,headers,agent:target.agent,hostname:'127.0.0.1',port:target.port})
  proxy.on('error',fail)
  const abort=()=>proxy.destroy()
  const down=socket||res
  down.once('close',abort)
  proxy.on('response',r=>{
    if(socket){r.destroy();return fail()}
    const h={...r.headers}
    delete h['set-cookie']
    delete h.connection
    if(h.location?.startsWith('http://'+target.host+'/'))h.location=h.location.slice(('http://'+target.host).length)
    res.writeHead(r.statusCode,h)
    r.on('error',fail).pipe(res)
  })
  proxy.on('upgrade',(r,up,initial)=>{
    if(!socket){up.destroy();return fail()}
    socket.on('error',()=>up.destroy())
    up.on('error',()=>socket.destroy())
    up.on('close',()=>socket.destroy())
    socket.on('close',()=>up.destroy())
    const lines=['HTTP/1.1 101 Switching Protocols','Connection: Upgrade','Upgrade: websocket']
    for(const k of ['sec-websocket-accept','sec-websocket-protocol','sec-websocket-extensions']){
      if(r.headers[k])lines.push(k+': '+r.headers[k])
    }
    socket.write(lines.join('\r\n')+'\r\n\r\n')
    if(head?.length)up.write(head)
    if(initial.length)socket.write(initial)
    up.pipe(socket).pipe(up)
    target.onUpgrade?.()
  })
  if(socket)proxy.end()
  else req.on('error',abort).pipe(proxy)
}
function handlers(handler){
  const server=http.createServer((request,response)=>handler({request,response}))
  server.on('upgrade',(request,socket,head)=>{
    socket.on('error',()=>socket.destroy())
    if(request.headers.upgrade?.toLowerCase()!=='websocket')return socket.destroy()
    handler({request,socket,head})
  })
  server.on('connect',(_req,s)=>s.destroy())
  return server
}

async function owner(launchUrl){
  const u=new URL(launchUrl)
  if(u.protocol!=='http:'||u.hostname!=='127.0.0.1'||!u.port||u.pathname!=='/'||!u.searchParams.has('token'))throw Error('expected a local dsh web launch URL')
  const auth=await fetch(u,{redirect:'manual',signal:AbortSignal.timeout(10000)})
  const cookie=auth.headers.getSetCookie().find(c=>c.startsWith('dsh-auth-'))?.split(';')[0]
  await auth.body?.cancel()
  if(![302,303].includes(auth.status)||!cookie)throw Error('Harness rejected local login')
  const agent=new http.Agent({keepAlive:true,maxSockets:64})
  const target={host:u.host,port:u.port,cookie,agent}
  const service=handlers(x=>forward(x,target))
  return {service,agent}
}

// Desktop ships the Web dist in the shell, without a static Host fallback.
// Only this fixed set of asset paths is allowed. APIs and plugin modules still
// pass through the authenticated Host as the same Peer that rendered the index.
function desktopAssets(root,ctx,peer){
  const types={'.js':'text/javascript','.css':'text/css','.svg':'image/svg+xml','.json':'application/json',
    '.woff2':'font/woff2','.png':'image/png','.ico':'image/x-icon','.webmanifest':'application/manifest+json',
    '.wasm':'application/wasm','.webp':'image/webp','.html':'text/html; charset=utf-8'}
  const base=realpath(root)
  return (req,res,url,fail)=>{
    const index=['/','/index.html'].includes(url.pathname)
    if(!index&&!/^\/(?:assets\/|favicon[\w.-]*$|icon-[\w.-]+$|apple-touch-icon\.png$|manifest\.webmanifest$)/.test(url.pathname))return false
    if(!['GET','HEAD'].includes(req.method)){res.writeHead(405).end();return true}
    ;(async()=>{
      const dir=await base
      const file=await realpath(resolve(dir,index?'index.html':'.'+decodeURIComponent(url.pathname)))
      if(!file.startsWith(dir+sep))throw Error('invalid asset')
      const content=await readFile(file)
      if(peer.signal.aborted)throw Error('peer closed')
      const body=index?ctx.webServer.renderIndex(content.toString('utf8'),peer):content
      res.writeHead(200,{'content-type':types[extname(file)]??'application/octet-stream','cache-control':index?'no-store':'no-cache'})
      res.end(req.method==='HEAD'?undefined:body)
    })().catch(e=>{if(e.code==='ENOENT')res.writeHead(404).end();else fail(e)})
    return true
  }
}

// Use a separate ephemeral credential for each authenticated tunnel session.
// It exists only on the Host loopback hop. Never forward a Desktop owner cookie.
export function peerProvider(ctx,{webRoot}={}){
  const peers=new Map()
  const unregister=ctx.connection.authentication.register({
    authenticate({headers}){
      const cookie=typeof headers.get==='function'?headers.get('cookie'):headers.cookie
      return typeof cookie==='string'?peers.get(cookie):undefined
    }
  })
  return {
    async create(){
      const url=new URL(ctx.webServer.getOrigin())
      if(url.protocol!=='http:'||url.hostname!=='127.0.0.1'||!url.port)throw Error('expected a loopback Harness Host')
      if(webRoot)await realpath(webRoot)
      const peer=ctx.connection.createPeer({principal:{kind:'owner'}})
      const cookie='neko-session='+randomBytes(32).toString('hex')
      peers.set(cookie,peer)
      const agent=new http.Agent({keepAlive:true,maxSockets:64})
      const target={host:url.host,port:url.port,cookie,agent,staticPage:webRoot?desktopAssets(webRoot,ctx,peer):undefined}
      const service=handlers(x=>forward(x,target))
      return {service,async close(){
        peers.delete(cookie)
        agent.destroy()
        await peer.dispose()
      }}
    },
    async close(){await unregister()}
  }
}

export async function registerHarness({ipc,launchUrl,provider}){
  const clients=new Map()
  async function dispose(entry){
    clearTimeout(entry.idle)
    const client=await entry.ready.catch(()=>null)
    if(client?.close)await client.close()
    else client?.agent.destroy()
  }
  const registration=await registerScoped(ipc,async(socket,{sessionId,publicKey})=>{
    let entry=clients.get(sessionId)
    if(!entry){
      if(clients.size>=64)throw Error('too many Harness sessions')
      entry={key:publicKey,ready:provider?provider.create():owner(launchUrl),count:0}
      clients.set(sessionId,entry)
    }
    if(entry.key!==publicKey)throw Error('session mismatch')
    clearTimeout(entry.idle)
    entry.count++
    socket.once('close',()=>{
      if(--entry.count!==0)return
      entry.idle=setTimeout(()=>{
        clients.delete(sessionId)
        void dispose(entry).catch(()=>{})
      },15000)
      entry.idle.unref()
    })
    const {service}=await entry.ready
    if(socket.destroyed)return
    service.emit('connection',socket)
    socket.resume()
  })
  return {close:async()=>{
    await registration.close()
    await Promise.all([...clients.values()].map(dispose))
    clients.clear()
  }}
}

export async function harnessClient({session,service='harness',onUpgrade}){
  // A Windows pipe cannot propagate the remote HTTP FIN as a half-close.
  // Retire free sockets before the Host HTTP server's 5s idle timeout. An
  // active request or upgraded WebSocket must never be replayed on a new pipe.
  const agent=new http.Agent({keepAlive:true,maxSockets:48,timeout:3000})
  agent.createConnection=(_,cb)=>{session.open(service).then(s=>{cb(null,s);s.resume()},cb)}
  const secret=randomBytes(32).toString('hex')
  const name='dsh-auth-neko-'+randomBytes(10).toString('hex')
  let authority
  const server=handlers(x=>{
    const h=x.request.headers
    if(h.host!==authority || (h.origin && h.origin!=='http://'+authority) ||
       !h.cookie?.split(/;\s*/).includes(name+'='+secret)){
      if(x.socket)x.socket.destroy()
      else x.response.writeHead(403).end()
      return
    }
    forward(x,{agent,host:'127.0.0.1',port:80,onUpgrade})
  })
  const downstream=new Set()
  server.on('connection',s=>{downstream.add(s);s.once('close',()=>downstream.delete(s))})
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  authority='127.0.0.1:'+server.address().port
  const origin='http://'+authority
  let closed=false
  const close=()=>{if(closed)return;closed=true;for(const s of downstream)s.destroy();server.close();agent.destroy()}
  session.done?.then(close)
  return {origin,name,secret,close}
}
