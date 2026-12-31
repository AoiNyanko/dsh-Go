// The Host keeps its launch token and authority-bound cookie. Only an explicitly
// granted full-control service may reach this socket. No remote address headers
// or upstream credentials are accepted from HTTP callers.
import http from 'node:http'
import {randomBytes} from 'node:crypto'
import {once} from 'node:events'
import {registerScoped,logText} from '../sdk.mjs'
import {readFile,realpath} from 'node:fs/promises'
import {extname,resolve,sep} from 'node:path'

function forward({request:req, response:res, socket, head},target){
  const fail=error=>{
    if(['1','true'].includes(process.env.NEKO_DEBUG)){
      const code=['ECONNREFUSED','ECONNRESET','ETIMEDOUT','EPIPE'].includes(error?.code)?' ('+error.code+')':''
      console.warn('[NekoTunnel] [DEBUG] '+logText(
        'Workspace proxy · The request did not complete.','工作区转发 · 请求未完成',
        'ワークスペース転送 · リクエストが完了しませんでした。','작업 공간 프록시 · 요청이 완료되지 않았습니다.')+code)
    }
    if(socket) socket.destroy();else if(res.headersSent)res.destroy();else res.writeHead(502).end()
  }
  if(!/^\/(?!\/)/.test(req.url) || req.method==='CONNECT') return fail()
  // The browser may never request another login or open a raw API peer.
  if(target.cookie) {
    const u=new URL('http://localhost'+req.url)
    if(!socket&&['/api/nekotunnel/settings','/api/nekotunnel/tools'].includes(u.pathname)){
      res.writeHead(403,{'Cache-Control':'no-store'}).end()
      return
    }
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
    if(target.parent && h['content-type']?.includes('text/html')){
      // Add a restriction, never remove a policy supplied by the Host.
      h['content-security-policy']=[...(h['content-security-policy']?[h['content-security-policy']]:[]),
        'frame-ancestors '+target.parent]
    }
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
export function peerProvider(ctx,{webRoot,onPeer,onPrompt,onLend}={}){
  const peers=new Map()
  const unregister=ctx.connection.authentication.register({
    authenticate({headers}){
      const cookie=typeof headers.get==='function'?headers.get('cookie'):headers.cookie
      return typeof cookie==='string'?peers.get(cookie):undefined
    }
  })
  return {
    async create(session){
      const url=new URL(ctx.webServer.getOrigin())
      if(url.protocol!=='http:'||url.hostname!=='127.0.0.1'||!url.port)throw Error('expected a loopback Harness Host')
      if(webRoot)await realpath(webRoot)
      const peer=ctx.connection.createPeer({principal:{kind:'owner'}})
      try {onPeer?.(peer,session)}
      catch{await peer.dispose();throw Error('Device binding failed')}
      const cookie='neko-session='+randomBytes(32).toString('hex')
      peers.set(cookie,peer)
      const agent=new http.Agent({keepAlive:true,maxSockets:64})
      const target={host:url.host,port:url.port,cookie,agent,staticPage:webRoot?desktopAssets(webRoot,ctx,peer):undefined}
      const service=handlers(x=>{
        if(!x.socket&&x.request.url==='/__neko/workspaces'&&x.request.method==='GET'){
          const registry=ctx.get?.('workspaceRegistry')
          let projects=[],archived=[]
          try{
            projects=(registry?.list()??[]).map(w=>({id:w.id,name:w.title,
              path:w.path??w.defaultEnvironment?.resources?.[0]?.path,sessionIds:w.sessionIds}))
            archived=registry?.archivedSessionIds??[]
          }catch{}
          x.response.writeHead(200,{'Content-Type':'application/json','Cache-Control':'no-store'})
            .end(JSON.stringify({projects,archived}))
          return
        }
        const req=x.request
        if(onPrompt&&req.method==='POST'&&req.url==='/api/session/prompt'){
          let size=0
          const chunks=[]
          req.on('data',chunk=>{size+=chunk.length;if(size<=1048576)chunks.push(chunk)})
          req.once('end',()=>{
            if(size>1048576)return
            try{onPrompt(peer,JSON.parse(Buffer.concat(chunks)).payload.args.request)}catch{}
          })
        }
        forward(x,target)
      })
      return {service,lend:onLend && (socket=>onLend(peer,socket)),async close(){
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
      entry={key:publicKey,ready:provider?provider.create({sessionId,publicKey}):owner(launchUrl),count:0}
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
    const {service,lend}=await entry.ready
    if(socket.destroyed)return
    // One authenticated MUX stream per local socket. NUL cannot start an HTTP method.
    if(lend){
      const idle=()=>socket.destroy()
      socket.setTimeout(15000,idle)
      socket.once('data',first=>{
        socket.setTimeout(0)
        socket.off('timeout',idle)
        socket.pause()
        socket.unshift(first)
        if(first[0]===0)lend(socket)
        else {service.emit('connection',socket);socket.resume()}
      })
    }else service.emit('connection',socket)
    socket.resume()
  })
  return {close:async()=>{
    await registration.close()
    await Promise.all([...clients.values()].map(dispose))
    clients.clear()
  }}
}

export async function harnessClient({session,service='harness',onUpgrade,browser}){
  // A Windows pipe cannot propagate the remote HTTP FIN as a half-close.
  // Retire free sockets before the Host HTTP server's 5s idle timeout. An
  // active request or upgraded WebSocket must never be replayed on a new pipe.
  const agent=new http.Agent({keepAlive:true,maxSockets:48,timeout:3000})
  agent.createConnection=(_,cb)=>{session.open(service).then(s=>{cb(null,s);s.resume()},cb)}
  const secret=randomBytes(32).toString('hex')
  const name='dsh-auth-neko-'+randomBytes(10).toString('hex')
  let authority
  const probe=randomBytes(16).toString('hex')
  const tickets=new Map(),targets=new Map(),readers=new Set()
  const server=handlers(x=>{
    const h=x.request.headers
    // A forwarded controller tab has a different loopback. Check the listener
    // before posting the one-use ticket there. No cookies or session data.
    if(browser&&!x.socket&&x.request.url==='/__neko/probe'&&x.request.method==='GET'&&
       h.host===authority&&h.origin===browser&&!h.cookie){
      return x.response.writeHead(200,{'Content-Type':'text/plain','Cache-Control':'no-store',
        'Access-Control-Allow-Origin':browser}).end(probe)
    }
    // Server-side read-only follower. The private header is stripped by forward().
    if(x.socket&&x.request.url==='/api/remote.mux'&&!h.origin&&
       h.host==='127.0.0.1:'+server.address().port&&readers.delete(h['x-neko-session'])){
      return forward(x,{agent,host:'127.0.0.1',port:80})
    }
    // A separate host-only cookie for each remote workspace. Never put an
    // owner credential, launch ticket, or tunnel password in a URL.
    if(browser && !x.socket && x.request.url==='/__neko/open' && h.host===authority &&
       x.request.method==='POST' && h.origin===browser &&
       h['content-type']==='application/x-www-form-urlencoded' && h['content-length']==='71'){
      let body=''
      x.request.on('data',b=>{body+=b})
      x.request.on('end',()=>{
        const value=body.slice(7),ticket=tickets.get(value)
        if(closed || !ticket || Date.now()>ticket.until || body!=='ticket='+value) return x.response.writeHead(403).end()
        tickets.delete(value)
        const suffix=ticket.embedded?'-frame':''
        targets.set(suffix,ticket.target)
        const flags=ticket.embedded?'SameSite=None; Secure; Partitioned':'SameSite=Lax'
        x.response.writeHead(303,{'Set-Cookie':name+suffix+'='+secret+'; Path=/; HttpOnly; '+flags,
          Location:'/','Referrer-Policy':'no-referrer','Cache-Control':'no-store'}).end()
      })
      return
    }
    const cookies=h.cookie?.split(/;\s*/)??[]
    const frame=cookies.includes(name+'-frame='+secret)
    if(h.host!==authority || (h.origin && h.origin!=='http://'+authority) ||
       (!frame&&!cookies.includes(name+'='+secret))){
      if(x.socket)x.socket.destroy()
      else x.response.writeHead(403).end()
      return
    }
    if(!x.socket&&x.request.url==='/__neko/target'){
      const target=targets.get(frame?'-frame':'')
      if(!target)return x.response.writeHead(204).end()
      return x.response.writeHead(200,{'Content-Type':'application/json','Cache-Control':'no-store'})
        .end(JSON.stringify(target))
    }
    // Lending calls originate in the controller process, never the embedded page.
    if(/^\/(?:__neko\/|api\/nekotunnel\/lend)/.test(x.request.url)){
      if(x.socket)return x.socket.destroy()
      return x.response.writeHead(403).end()
    }
    forward(x,{agent,host:'127.0.0.1',port:80,onUpgrade,parent:browser})
  })
  const downstream=new Set()
  server.on('connection',s=>{downstream.add(s);s.once('close',()=>downstream.delete(s))})
  server.listen(0,'127.0.0.1')
  await once(server,'listening')
  authority=(browser?'nt-'+randomBytes(12).toString('hex')+'.localhost':'127.0.0.1')+':'+server.address().port
  const origin='http://'+authority
  let closed=false
  const close=()=>{if(closed)return;closed=true;for(const s of downstream)s.destroy();server.close();agent.destroy()}
  session.done?.then(close)
  function launch({sessionId,workspaceId,embedded=false}={}){
    if(!browser||closed)throw Error('Workspace unavailable')
    for(const [id,t] of tickets)if(Date.now()>t.until)tickets.delete(id)
    if(tickets.size>=16)throw Error('Too many pending launches')
    const value=randomBytes(32).toString('hex')
    tickets.set(value,{until:Date.now()+30000,embedded,
      target:{sessionId,workspaceId,embedded,parentOrigin:browser}})
    return {url:origin+'/__neko/open',ticket:value,origin}
  }
  // Keep raw requests on the same authenticated tunnel, without handing Host
  // cookies to the browser or resolving a local proxy hostname from Node.
  function request(path,body,signal){
    if(closed||!['/api/nekotunnel/lend','/api/session/list','/__neko/workspaces','/api/session/page','/api/session/events'].includes(path))
      return Promise.reject(Error('Unsupported workspace request'))
    return new Promise((resolve,reject)=>{
      const payload=body===undefined?undefined:Buffer.from(JSON.stringify(body))
      const req=http.request({agent,host:'127.0.0.1',port:80,path,signal,
        method:payload?'POST':'GET',headers:payload?{'content-type':'application/json','content-length':payload.length}:{}},res=>{
        const chunks=[]
        let size=0
        res.on('error',reject)
        res.on('data',part=>{
          if((size+=part.length)>8*1024*1024)return res.destroy(Error('Workspace response too large'))
          chunks.push(part)
        })
        res.on('end',()=>{
          try{
            if(res.statusCode!==200)throw Object.assign(Error('Workspace unavailable'),{status:res.statusCode})
            resolve(JSON.parse(Buffer.concat(chunks).toString()))
          }catch(e){reject(e)}
        })
      })
      req.on('error',reject)
      req.end(payload)
    })
  }
  function followSocket(){
    if(closed)throw Error('Device offline')
    const key=randomBytes(32).toString('hex')
    const socket=new WebSocket('ws://127.0.0.1:'+server.address().port+'/api/remote.mux',{headers:{'x-neko-session':key}})
    readers.add(key)
    socket.addEventListener('close',()=>readers.delete(key),{once:true})
    return socket
  }
  return {origin,name,secret,close,launch,request,followSocket,probe}
}
