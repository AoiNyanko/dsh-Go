// Receive tool offers on a peer-bound stream. Only local policy and public labels
// outlive it. No upstream commands, URLs, schemas or credentials enter Settings.
import {createHash,randomUUID} from 'node:crypto'
import {mkdir,readFile,rename,unlink,writeFile} from 'node:fs/promises'
import {join} from 'node:path'
import {logText} from '../sdk.mjs'

const digest=value=>createHash('sha256').update(JSON.stringify(value)).digest('hex')
const reject=()=>{throw Error('Unavailable tool or invalid request')}
function ids(items=[]){
  if(!Array.isArray(items)||items.length>128||!items.every(i=>typeof i==='string'&&i.length&&i.length<=180))reject()
  return [...new Set(items)]
}
function text(value,limit){
  if(typeof value!=='string'||value.length>limit||value.includes('\0'))reject()
  return value
}
function checkRoute(row,session){
  return row.enabled&&row.approved&&!row.blocked.includes(session)&&
    (row.sessions.includes(session)||row.extra.includes(session))
}
function inventory(ctx){
  const local=ctx.get?.('tools')
  try{
    return (local?.getAll()??[]).filter(t=>/^mcp__[\w-]+$/.test(t.name))
      .map(t=>({id:t.name,name:t.name,description:String(t.description??'').slice(0,2048),inputSchema:t.parameters}))
  }catch{return []}
}
function endCall(call,error,value){
  if(!call)return
  call.peer.calls.delete(call.id)
  call.signal?.removeEventListener('abort',call.abort)
  clearTimeout(call.timer)
  if(error)call.reject(Error(error))
  else call.resolve({result:value??null})
}

export async function installLending(ctx,dir){
  const path=join(dir,'managed-tools.json')
  const seen=new Map(),disposed=new WeakSet(),peers=new WeakMap(),active=new Map(),bindings=new Map()
  const saved=JSON.parse(await readFile(path,'utf8').catch(e=>{if(e.code==='ENOENT')return '[]';throw e}))
  const grant=new Map(saved.map(r=>[r.id,r]))
  const origins=new Map()
  function prompt(auth,request){
    const peer=peers.get(auth)
    if(!peer||typeof request?.sessionId!=='string'||typeof request.requestId!=='string'||
        request.sessionId.length>180||request.requestId.length>180)return
    const key=JSON.stringify([request.sessionId,request.requestId])
    if(!origins.has(key))origins.set(key,digest(peer.publicKey).slice(0,8))
    if(origins.size>256)origins.delete(origins.keys().next().value)
  }
  const routes=[]
  let closed=false,pending=Promise.resolve()
  function save(){
    const data=JSON.stringify([...grant.values()])
    pending=pending.catch(()=>{}).then(async()=>{
      await mkdir(dir,{recursive:true,mode:0o700})
      const tmp=path+'.'+randomUUID()
      try{
        await writeFile(tmp,data,{mode:0o600,flag:'wx'})
        await rename(tmp,path)
      }finally{await unlink(tmp).catch(()=>{})}
    })
    return pending
  }
  function current(id){
    for(const peer of [...active.values()].reverse())if(peer.items.has(id))return peer
  }
  function list(){
    return [...grant.values()].map(row=>({...row,online:!!current(row.id),sessions:current(row.id)?.sessions??[]}))
  }
  function withdraw(peer){
    if(active.get(peer.sessionId)!==peer)return
    active.delete(peer.sessionId)
    clearTimeout(peer.timer)
    peer.wake?.()
    for(const c of peer.calls.values())endCall(c,c.sent?'provider_offline_result_unknown':'provider_offline')
    sync()
  }
  function invoke(peer,id,session,args,signal){
    const tool=peer.items.get(id)
    if(!tool||current(id)!==peer||!checkRoute({...grant.get(id),sessions:peer.sessions},session))reject()
    if(peer.calls.size>=16)throw Error('Provider busy')
    signal?.throwIfAborted()
    return new Promise((resolve,reject)=>{
      const c={peer,id:randomUUID(),ref:id,sessionId:session,args,tool:tool.id,signal,resolve,reject}
      c.abort=()=>endCall(c,c.sent?'cancelled_result_unknown':'cancelled')
      c.timer=setTimeout(c.abort,90000)
      peer.calls.set(c.id,c)
      signal?.addEventListener('abort',c.abort,{once:true})
      peer.wake?.()
    })
  }
  function sync(){
    const wanted=new Map()
    if(!closed)for(const [id,row] of grant){
      const peer=current(id)
      if(!peer||!row.approved||!row.enabled)continue
      const info=peer.items.get(id)
      for(const sid of new Set([...peer.sessions,...row.extra])){
        if(row.blocked.includes(sid))continue
        const agent=seen.get(sid)??ctx.get?.('agents')?.get(sid)
        if(agent&&!disposed.has(agent))wanted.set(id+':'+sid,{agent,peer,info,row,sid})
      }
    }
    for(const [key,old] of bindings){
      const next=wanted.get(key)
      if(next?.agent===old.agent&&next.peer===old.peer&&next.row===old.row)continue
      bindings.delete(key)
      old.dispose()
    }
    for(const [key,b] of wanted){
      if(bindings.has(key))continue
      const {agent,peer,info,row,sid}=b
      try{
        b.dispose=agent.ctx.tools.register({
          name:'borrow_'+row.id.slice(0,12)+'_'+info.name.replace(/[^\w-]/g,'_').slice(0,39),
          description:'['+row.source+' · '+row.name+'] '+info.description,
          parameters:info.inputSchema,
          output:{schema:{type:'object',properties:{result:{}},required:['result']},
            render:(_args,value)=>[{type:'text',text:JSON.stringify(value.result)}]},
          execute:async(args,exec)=>{
            if(exec.agent!==agent||bindings.get(key)!==b)reject()
            return invoke(peer,row.id,sid,args,exec.signal)
          }
        })
        bindings.set(key,b)
      }catch{ctx.logger?.warn?.('[NekoTunnel] [WARN] '+logText(
        'Managed tools · Skipped registration because the tool definition failed validation.',
        '托管工具 · 工具定义未通过校验，已跳过注册',
        '管理ツール · ツール定義の検証に失敗したため、登録をスキップしました。',
        '관리 도구 · 도구 정의가 검증을 통과하지 못해 등록을 건너뛰었습니다.'))}
    }
    for(const peer of active.values())for(const c of peer.calls.values())
      if(bindings.get(c.ref+':'+c.sessionId)?.peer!==peer)endCall(c,c.sent?'revoked_result_unknown':'revoked')
  }
  function bind(peer,{sessionId,publicKey}){
    if(!sessionId||!publicKey||peer.signal.aborted||peers.has(peer))reject()
    const ref={sessionId,publicKey,items:new Map(),calls:new Map(),sessions:[]}
    peers.set(peer,ref)
    peer.signal.addEventListener('abort',()=>{withdraw(peers.get(peer));peers.delete(peer)},{once:true})
  }
  async function manage(p){
    const row=grant.get(p.id)
    if(!row)reject()
    const next={...row}
    switch(p.op){
      case 'approve':next.approved=next.enabled=true;break
      case 'disable':next.enabled=false;break
      case 'enable':if(!row.approved)reject();next.enabled=true;break
      case 'edit':
        if(p.name!==undefined)next.name=text(p.name,100).trim()||row.name
        if(p.extra!==undefined)next.extra=ids(p.extra)
        if(p.blocked!==undefined)next.blocked=ids(p.blocked)
        break
      case 'remove':
        for(const peer of active.values())if(peer.items.has(row.id))peer.removed.add(row.id)
        grant.delete(row.id)
        break
      default:reject()
    }
    if(p.op!=='remove')grant.set(row.id,next)
    sync()
    await save()
    return {ok:true}
  }
  async function poll(auth,p,signal){
    let peer=peers.get(auth)
    if(closed||!peer||auth.signal.aborted)reject()
    const loan=text(p.loan??'',64)
    if(p.action==='close'){if((peer.loan??'')===loan)withdraw(peer);return {ok:true}}
    const previous=peer
    if((peer.loan??'')!==loan)peer={sessionId:peer.sessionId,publicKey:peer.publicKey,
      loan,removed:peer.removed,items:new Map(),calls:new Map(),sessions:[]}
    if(p.action!=='poll'||peer.polling||!Array.isArray(p.tools)||p.tools.length>64||
      !Array.isArray(p.results)||p.results.length>32)reject()
    const source=(text(p.name,100)||'Harness')+' · '+digest(peer.publicKey).slice(0,8)
    const sessions=ids(p.sessions),items=new Map(),newRows=[],offered=new Set()
    peer.removed??=new Set()
    for(const raw of p.tools){
      const t={id:text(raw.id,128),name:text(raw.name,128),description:text(raw.description??'',2048),inputSchema:raw.inputSchema}
      if(!t.id||!t.name||!t.inputSchema||t.inputSchema.type!=='object'||JSON.stringify(t.inputSchema).length>32768)reject()
      const id=digest([peer.publicKey,t])
      if(offered.has(t.id))reject()
      offered.add(t.id)
      if(peer.removed.has(id))continue
      if(!grant.has(id))newRows.push({id,source,name:t.name,approved:false,enabled:false,extra:[],blocked:[]})
      items.set(id,t)
    }
    if(grant.size+newRows.length>512)reject()
    peer.polling=true
    clearTimeout(peer.timer)
    const abort=()=>withdraw(peer)
    signal.addEventListener('abort',abort,{once:true})
    try{
      signal.throwIfAborted()
      if(previous!==peer){withdraw(previous);peers.set(auth,peer)}
      active.set(peer.sessionId,peer)
      peer.sessions=sessions
      peer.items=items
      for(const row of newRows)grant.set(row.id,row)
      if(newRows.length)await save()
      sync()
      for(const r of p.results){
        const c=peer.calls.get(r.id)
        if(c?.sent)endCall(c,r.error?'provider_failed':null,r.value)
      }
      const ready=()=>[...peer.calls.values()].filter(c=>!c.sent)
      if(!ready().length&&active.get(peer.sessionId)===peer)await new Promise(resolve=>{
        // A response may be ready just after we sent a call. Do not hold it
        // behind a full idle long poll, especially for interactive tools.
        const timer=setTimeout(()=>peer.wake(),peer.calls.size?300:2000)
        peer.wake=()=>{clearTimeout(timer);peer.wake=undefined;resolve()}
      })
      signal.throwIfAborted()
      const calls=ready().map(c=>{c.sent=true;return {id:c.id,tool:c.tool,args:c.args,sessionId:c.sessionId}})
      const offers=p.tools.map(raw=>{
        const id=[...items].find(([,t])=>t.id===raw.id)?.[0]
        const row=grant.get(id)
        const state=!row?'removed':!row.approved?'pending':!row.enabled?'disabled':
          sessions.some(s=>bindings.get(id+':'+s)?.peer===peer)?'ready':
          sessions.some(s=>checkRoute({...row,sessions},s))?'waiting':'blocked'
        return {id:raw.id,state}
      })
      return {ok:true,calls,offers}
    }catch(e){withdraw(peer);throw e}
    finally{
      peer.polling=false
      signal.removeEventListener('abort',abort)
      if(active.get(peer.sessionId)===peer)peer.timer=setTimeout(abort,12000)
    }
  }
  async function execute(id,args,signal){
    if(!inventory(ctx).some(t=>t.id===id))reject()
    const batch=await ctx.get('tools').execute({calls:[{type:'tool-call',id:randomUUID(),name:id,
      arguments:JSON.stringify(args)}],signal:AbortSignal.any([signal,AbortSignal.timeout(80000)])})
    const result=batch.results[0].result
    if(result.isError)reject()
    return result.value
  }
  const tools=()=>inventory(ctx)
  if(ctx.on){
    // Harness snapshots tools before pre-step, immediately after claiming the inbox.
    routes.push(ctx.on('agent/inbox/claimed',({agent})=>{
      if(!disposed.has(agent)){seen.set(agent.id,agent);sync()}
    },{global:true}))
    routes.push(ctx.on('agent/pre-step',async({agent},next)=>{
      const result=await next()
      if(result.kind!=='enter')return result
      return {...result,messages:result.messages.map(message=>{
        if(message.source?.kind!=='user'||!Array.isArray(message.content))return message
        const key=JSON.stringify([agent.id,message.source.rpcId])
        const origin=origins.get(key)
        if(!origin)return message
        origins.delete(key)
        return {...message,content:[...message.content,{type:'text',
          text:'[NekoTunnel sender device: '+origin+'. Match this fingerprint in borrowed tool descriptions for this device. Other authorized devices remain available when requested.]'}]}
      })}
    },{global:true}))
    routes.push(ctx.on('agent/created',({agent})=>{seen.set(agent.id,agent);sync()},{global:true}))
    routes.push(ctx.on('agent/disposed',({agent})=>{
      disposed.add(agent)
      if(seen.get(agent.id)===agent)seen.delete(agent.id)
      sync()
    },{global:true}))
  }
  for(const local of [false,true]){
    const endpoint='/api/nekotunnel/'+(local?'tools':'lend')
    const handler=async(req,res,auth)=>{
      res.setHeader('Content-Type','application/json')
      res.setHeader('Cache-Control','no-store')
      if(req.method!=='POST'||req.url!==endpoint||auth?.principal?.kind!=='owner'||
        !req.headers['content-type']?.startsWith('application/json')||
        (local?(peers.has(auth)||req.headers['x-nekotunnel']!=='1'||req.headers.cookie?.includes('neko-session=')||
          !['127.0.0.1','::1','::ffff:127.0.0.1'].includes(req.socket.remoteAddress)||
          !/^(127\.0\.0\.1|localhost|\[::1\]):\d+$/.test(req.headers.host)||
          req.headers.origin!=='http://'+req.headers.host||req.headers.forwarded||req.headers['x-forwarded-for']):!peers.has(auth))){
        res.writeHead(403).end('{}');return
      }
      const cancel=new AbortController()
      res.once('close',()=>{if(!res.writableFinished)cancel.abort()})
      try{
        let body=''
        req.setEncoding('utf8')
        for await(const chunk of req){body+=chunk;if(body.length>2097152)reject()}
        const p=JSON.parse(body)
        let result
        if(!local)result=await poll(auth,p,cancel.signal)
        else if(p.action==='list')result={ok:true,tools:tools(),managed:list()}
        else if(p.action==='managed')result=await manage(p)
        else if(p.action==='execute')result={ok:true,value:await execute(p.id,p.args,cancel.signal)}
        else reject()
        res.end(JSON.stringify(result))
      }catch{if(!res.destroyed)res.writeHead(400).end('{"ok":false}')}
    }
    routes.push(ctx.webServer.register({kind:'exact',path:endpoint,handler}))
  }
  async function close(){
    closed=true
    for(const peer of active.values())withdraw(peer)
    for(const off of routes.reverse())if(typeof off==='function')await off()
    seen.clear()
    await pending
  }
  return {bind,prompt,list,manage,poll,tools,execute,close}
}
