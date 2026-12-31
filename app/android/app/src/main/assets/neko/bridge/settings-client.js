// Browser half of @aoinyanko/dsh-nekotunnel. Uses Harness's shared React.
window.__ModuleLoader__.load({
  id:'@aoinyanko/dsh-nekotunnel',
  factory(require){
    const {createElement:h,useState,useEffect,useRef}=require('react')
    const endpoint='/api/nekotunnel/settings'
    async function call(action,params={}){
      const response=await fetch(endpoint,{method:'POST',credentials:'same-origin',redirect:'error',
        headers:{'Content-Type':'application/json','X-NekoTunnel':'1'},body:JSON.stringify({action,...params})})
      if(!response.ok){
        const status=await response.json().catch(()=>null)
        throw Object.assign(Error(String(response.status)),{code:status?.code})
      }
      return response.json()
    }
    function row(...children){return h('div',{className:'nt-row'},...children)}
    function hint(text){return h('p',{className:'nt-hint'},text)}
    function button(text,onClick,disabled=false,main=false){
      return h('button',{type:'button',className:main?'nt-main':'',onClick,disabled},text)
    }
    function field(title,value,set,opts={}){
      return h('label',null,title,h('input',{value,onChange:e=>set(e.target.value),autoComplete:'off',spellCheck:false,...opts}))
    }
    function check(title,checked,set,disabled=false){
      return h('label',{className:'nt-check'},h('input',{type:'checkbox',checked,disabled,onChange:e=>set(e.target.checked)}),title)
    }
    function select(title,value,set,options){
      return h('label',null,title,h('select',{'aria-label':title,value,onChange:e=>set(e.target.value)},
        ...Object.entries(options).map(([key,text])=>h('option',{value:key,key},text))))
    }
    function Invite({id}){
      const [invite,set]=useState(null),[error,fail]=useState(false),[copied,copy]=useState(false)
      async function create(){
        try{fail(false);copy(false);set(await call('invite'))}
        catch{fail(true)}
      }
      useEffect(()=>{set(null)},[id])
      return h('div',null,row(button(invite?'收起配对码':'显示配对二维码',()=>invite?set(null):create()),
        invite&&button(copied?'已复制':'复制邀请链接',async()=>{
          try{await navigator.clipboard.writeText(invite.invite);copy(true)}catch{fail(true)}
        })),
        invite&&h('div',{className:'nt-entry'},
          invite.qr?h('img',{src:invite.qr,className:'nt-qr',alt:'用 DSH-Go 扫码配对'}):
            hint('配置较长，请复制邀请链接并在 DSH-Go 中粘贴。'),
          hint('连接时仍需机主批准或输入口令。'),
          h('details',null,h('summary',null,'查看邀请链接'),h('code',null,invite.invite))),
        error&&hint('操作失败，请重试或手动复制邀请链接。'))
    }
    function Server({data,profile,busy,run,prepare,connect}){
      const [host,H]=useState(profile?.server||'')
      const [key,K]=useState(profile?.key||'')
      const [api,A]=useState(profile?.api||'')
      const [encoded,E]=useState(''),[paste,P]=useState(false)
      const [network,N]=useState(()=>networkDefaults(profile)),[pair,F]=useState(null),[error,X]=useState('')
      const server=paste?encoded.trim():JSON.stringify({host,key,api,...network})
      const update=p=>N(prev=>({...prev,...p}))
      const invalid=!!networkError(network)
      async function parse(){
        try{
          const {favorite:f}=await call('parseInvite',{text:encoded.trim()})
          H(f.server);K(f.key);A(f.api||'');N(networkDefaults(f))
          F(f);X('');P(false)
        }catch{X('无法识别邀请。请粘贴 NekoTunnel 配对链接。')}
      }
      async function save(){
        const candidate=!paste&&pair&&pair.server===host&&pair.key===key?
          {...pair,server:host,key,api,...network}:null
        prepare(candidate)
        if(!await run('save',{server}))prepare(null)
      }
      return h('div',{className:'nt-pane'},
        hint('主控与被控共用服务器配置，各自保留独立的设备 ID。请只使用可信服务器。'),
        paste?h('label',null,'RustDesk 导出配置',h('textarea',{value:encoded,rows:3,spellCheck:false,
          onChange:e=>E(e.target.value),placeholder:'粘贴服务器配置或 config=…'})):
          h('div',{className:'nt-grid'},
            field('ID 服务器',host,H,{placeholder:'example.com:21116'}),
            relayField(network,update),
            field('服务器公钥 Key',key,K,{placeholder:'服务器公钥，不是设备私钥'}),
            field('API 地址（可选）',api,A,{placeholder:'https://example.com'})),
        paste&&!profile&&button('识别配对邀请',parse,busy||!encoded.trim()),
        !paste&&h(Network,{device:network,host:true,update,recent:recentNodes(data,host,key)}),
        !paste&&pair&&pair.server===host&&pair.key===key&&row(
          hint('来自设备 '+pair.peer+'，请核对服务器和公钥。'),
          button('仅用于连接此设备',()=>connect({...pair,server:host,key,api,...network}),busy||invalid)),
        error&&h('p',{role:'alert'},error),
        row(button('保存配置',save,busy||(paste?!server:!host.trim()||!key.trim()||invalid),true),
          button(paste?'手动填写':profile?'导入 RustDesk 配置':'粘贴配置或邀请',()=>{P(!paste);X('')},busy)),
        profile&&hint('切换服务器前请先断开连接并停止共享。保存后需重新启用随宿主启动。'))
    }
    function approvals(items,run,busy,remote=false){
      return (items||[]).map(x=>h('div',{className:'nt-entry',key:x.id},
        h('strong',null,'接入申请 · '+(x.client_id||'未知 ID')),
        h('code',null,x.key),hint((x.services||[]).join(' · ')),
        row(!remote&&x.client_id&&button('同意并记住',()=>run('approve_remember',{id:x.id}),busy),
          ...['approve','deny'].map(cmd=>button(cmd==='approve'?'同意此次接入':'拒绝',
          ()=>run(remote?'remote':cmd,{cmd,id:x.id}),busy)))))
    }
    function Policy({profile,busy,run}){
      const [mode,M]=useState(profile.mode),[enabled,A]=useState(profile.enabled),[ids,I]=useState(profile.ids.join(', '))
      const list=Array.from(new Set(ids.split(/[\s,，]+/).filter(Boolean)))
      const changed=mode!==profile.mode||enabled!==profile.enabled||list.slice().sort().join(',')!==profile.ids.join(',')
      return h('details',null,
        h('summary',null,'接入方式与 ID 白名单'),
        h('div',{className:'nt-pane'},
          h('label',null,'接入方式',h('select',{value:mode,onChange:e=>M(e.target.value)},
            h('option',{value:'both'},'密码或机主批准'),h('option',{value:'password'},'仅密码'),
            h('option',{value:'approve'},'仅机主批准'))),
          h('label',{className:'nt-check'},h('input',{type:'checkbox',checked:enabled,onChange:e=>A(e.target.checked)}),'仅允许以下主控 ID'),
          field('允许的主控 ID',ids,I,{placeholder:'用逗号或空格分隔'}),
          hint('白名单是额外限制。请填写主控 ID，连接时仍需通过验证。'),
          row(button('保存接入设置',()=>run('policy',{mode,enabled,ids:list}),busy||!changed||(enabled&&!list.length)))))
    }
    function PermanentPassword({busy,run,sharing,mode}){
      const [password,P]=useState(''),[repeat,R]=useState(''),[message,M]=useState('')
      const valid=/^[^\x00-\x1f\x7f-\x9f]{12,128}$/u.test(password)&&password.trim()===password
      const reset=()=>{P('');R('');M('')}
      async function change(clear){
        const warning=sharing?'这会断开当前接入本机的设备。':''
        if((clear||sharing)&&!window.confirm((clear?'清除固定密码？':'更改固定密码？')+warning))return
        const result=clear?run('clear_password'):run('set_password',{password})
        reset()
        if(await result)M(clear?'已清除固定密码。':'固定密码已保存，重启后仍然有效。')
      }
      return h('details',{onToggle:e=>{if(!e.currentTarget.open)reset()}},
        h('summary',null,'固定密码'),
        h('div',{className:'nt-pane'},
          hint(mode==='approve'?'当前为仅机主批准。切换到允许密码的接入方式后，固定密码才可使用。':
            '固定密码与临时密码都可以登录。固定密码不会随临时密码轮换。'),
          h('div',{className:'nt-grid'},
            field('新固定密码',password,v=>{P(v);M('')},{type:'password',autoComplete:'new-password',placeholder:'12 至 128 个字符'}),
            field('再次输入',repeat,R,{type:'password',autoComplete:'new-password'})),
          password&&!valid&&hint('请输入 12 至 128 个字符，首尾不要留空格。'),
          repeat&&repeat!==password&&hint('两次输入不一致。'),
          row(button('保存固定密码',()=>change(false),busy||!valid||password!==repeat,true),
            button('清除固定密码',()=>change(true),busy)),
          message&&h('p',{role:'status'},message)))
    }
    function Classic({profile,external,sharing,busy,run}){
      const legacy=profile.legacy
      const [files,F]=useState(legacy.files),[terminal,T]=useState(legacy.terminal),[forward,P]=useState(legacy.port_forward)
      const [share,S]=useState(!!legacy.files)
      const blocked=external?'请在管理独立服务的终端使用 nekotunnel legacy 配置。':
        !legacy.linux?'仅 Linux 被控端支持传统服务。':sharing?'请先停止共享，再保存并重新开启。':''
      const incompatible=legacy.totp?'传统客户端不支持两步验证。':profile.mode==='approve'?'传统客户端需要密码登录。':
        legacy.pinned?'白名单仅允许已绑定公钥的设备，传统客户端无法验证公钥。':''
      const disabled=!!blocked||busy,enabled=share||terminal||forward
      const changed=(share?files:'')!==legacy.files||terminal!==legacy.terminal||forward!==legacy.port_forward
      return h('details',null,h('summary',null,'传统 RustDesk 兼容'),
        h('div',{className:'nt-form nt-space'},
          hint('仅适用于传统客户端。远程桌面始终关闭。NekoTunnel 连接仍使用独立授权。'),
          blocked&&hint(blocked),incompatible&&hint(incompatible),
          profile.enabled&&hint('传统客户端只声明 ID，无法验证设备公钥。已绑定公钥的条目不会放行。'),
          check('共享专用目录',share,S,disabled),
          share&&field('已有目录的绝对路径',files,F,{disabled,placeholder:'/srv/share'}),
          check('允许 Shell（以服务账户执行命令）',terminal,T,disabled),
          check('允许 TCP 转发（可访问本机及其可达的内网服务）',forward,P,disabled),
          hint('实际访问还受服务器权限限制。保存后请核对随 Harness 启动共享的设置。'),
          button('保存兼容设置',()=>run('legacy',{files:share?files:null,terminal,port_forward:forward}),
            disabled||!changed||(enabled&&!!incompatible)||(share&&(!files.startsWith('/')||files==='/')))))
    }
    function Share({data:d,busy,run}){
      const [show,S]=useState(false)
      return h('div',{className:'nt-pane'},
        row(h('strong',null,'本机共享 ID'),h('code',null,d.profile.id)),
        h(Invite,{id:d.profile.id}),
        hint('允许接入的设备能完整操作此 Harness，包括修改设置、读写文件和执行命令。'),
        d.external?hint('独立运行时正在管理共享，请在启动它的终端中操作。'):
        row(button(d.sharing?'停止共享':'开启共享',()=>run(d.sharing?'stop':'start'),busy,!d.sharing),
          h('label',{className:'nt-check'},h('input',{type:'checkbox',checked:d.auto,disabled:busy,
            onChange:e=>run('auto',{enabled:e.target.checked})}),'随 Harness 启动共享')),
        !d.sharing&&!d.external&&h(Policy,{profile:d.profile,busy,run}),
        d.profile.legacy&&h(Classic,{key:JSON.stringify(d.profile.legacy),profile:d.profile,external:d.external,sharing:d.sharing,busy,run}),
        d.sharing&&d.password&&row('临时密码',h('code',null,show?d.password:'••••••••'),
          button(show?'隐藏':'显示',()=>S(!show)),button('换一换',()=>run('refresh_password'),busy)),
        !d.external&&h(PermanentPassword,{busy,run,sharing:d.sharing,mode:d.profile.mode}),
        ...approvals(d.pending,run,busy),
        ...(d.sessions||[]).map(x=>h('div',{key:x.session,className:'nt-entry'},
          h('strong',null,'在线设备 · '+(x.client_id||'未知 ID')),h('code',null,x.key),
          row(button(x.delegated?'撤销代审':'委托审批',()=>run(x.delegated?'revoke':'delegate',{session:x.session}),busy),
            button('断开设备',()=>run('disconnect',{session:x.session}),busy)))),
        !!d.devices?.length&&h('div',null,
          h('strong',null,'接入记录'),
          hint('记住后，具有相同 ID 和公钥的设备再次申请相同权限时自动通过。在线委托默认仅当次有效。可另行允许设备通过相同身份和权限验证后继续代审。'),
          ...[...d.devices].sort((a,b)=>b.last_login-a.last_login).map(x=>{
            const online=d.sessions?.some(s=>s.key===x.key&&s.client_id===x.client_id)
            return h('div',{key:x.id,className:'nt-entry'},
              row(h('strong',null,x.client_id),h('span',null,online?'在线':'离线'),h('span',null,x.trusted?'已记住许可':'需要验证')),
              hint('最近接入 · '+new Date(x.last_login).toLocaleString()),
              h('details',null,h('summary',null,'设备公钥'),h('code',null,x.key)),
              button(x.delegated?'撤销持续代审':'重连后继续代审',()=>{
                if(x.delegated||confirm('允许该设备重新验证后继续审批同权限范围内的其他设备？'))run('device_delegation',{device:x.id,enable:!x.delegated})
              },busy||!d.sessions||d.external),
              button(x.trusted?'撤销许可并移除':'移除记录',()=>{
                if(confirm('移除记录将断开该设备的所有连接，并撤销已记住的许可。仍可使用有效密码或重新申请接入。'))run('forget',{device:x.id})
              },busy||d.external))
          })))
    }
    // Single-use launch credentials never enter URLs or saved device entries.
    function launchForm({url,ticket,origin},frame){
      const target=new URL(url)
      if(target.origin!==origin||target.protocol!=='http:'||!/^nt-[a-f0-9]+\.localhost$/.test(target.hostname)||
        target.pathname!=='/__neko/open'||target.search||target.hash||target.username||target.password)throw Error('Untrusted workspace')
      const form=document.createElement('form'),input=document.createElement('input')
      Object.assign(form,{action:url,method:'post',target:frame||'_blank',hidden:true})
      if(!frame)form.rel='noopener'
      Object.assign(input,{type:'hidden',name:'ticket',value:ticket})
      form.append(input)
      document.body.append(form)
      try{form.submit()}finally{form.remove()}
    }
    async function reachable(remote){
      if(!remote.probe)return true
      const value=await fetch(remote.origin+'/__neko/probe',{credentials:'omit',redirect:'error',
        referrerPolicy:'no-referrer',signal:AbortSignal.timeout(2500)}).then(r=>r.text()).catch(()=>'')
      return value===remote.probe
    }
    function Connected({remote:x,busy,run,open}){
      const [requests,Q]=useState(null),[error,E]=useState('')
      async function list(){
        try{Q((await call('remote',{remoteId:x.id,cmd:'list'})).pending);E('')}
        catch{Q(null);E('请先由远端机主向当前连接委托审批。')}
      }
      async function standalone(){
        if(!await reachable(x)){E('此浏览器无法访问主控的本机端口，请通过「查看项目」读取会话。');return}
        try{launchForm(await call('launch',{id:x.id,generation:x.generation}))}
        catch{E('打开失败，请检查连接并允许打开新标签页。')}
      }
      return h('article',{className:'nt-entry'},
        row(h('strong',null,x.name||x.peer),x.name&&x.name!==x.peer&&h('code',null,x.peer),
          h('span',{className:'nt-live'},x.connecting?'正在连接或等待机主批准…':
            [({ws:'WS 中继',wss:'WSS 中继',hbbr:'TCP 中继'})[x.path]||x.path||'已连接',x.ipFamily,x.relay_server].filter(Boolean).join(' · '))),
        row(!x.connecting&&open&&button('查看项目',()=>open(x.id),false,true),
          !x.connecting&&button('新标签打开',standalone),!x.connecting&&button('接入申请',list,busy),
          button(x.connecting?'取消连接':'断开',()=>run('close',{id:x.id}),busy&&!x.connecting)),
        requests?.length===0&&hint('当前没有待处理的申请。'),
        ...approvals(requests,async(action,p)=>{await run(action,{...p,remoteId:x.id});await list()},busy,true),
        error&&h('p',{role:'alert'},error))
    }
    function networkDefaults(value){
      const mode=value?.relay_mode||(value?.relay?'':'auto')
      return {ip_family:value?.ip_family||'auto',wss:value?.wss||'',protocol:value?.protocol||'auto',
        relay_mode:mode,relay:mode==='auto'?'':value?.relay||'',
        relay_protocol:value?.relay_protocol||'auto',relay_rules:value?.relay_rules||[]}
    }
    function relayField(device,update){
      return field('中继服务器（可选）',device.relay,relay=>update({relay,relay_mode:relay.trim()?'fixed':'auto'}),
        {placeholder:'留空由 ID 服务器分配',maxLength:300})
    }
    function recentNodes(data,server,key){
      return (data.recentRelays||[]).filter(r=>r.server===server&&r.key===key).map(r=>r.relay)
    }
    function networkError(device){
      if(device.protocol==='wss'&&!device.wss.trim())return '使用 WSS 信令需要填写 WSS 网关。'
      const nodes=new Set()
      for(const [i,{relay,protocol,url}] of device.relay_rules.entries()){
        const label='中继规则 '+(i+1)+' · '
        const node=relay.trim().toLowerCase()
        if(!node||/[\s@\\/?#]/.test(node))return label+'请填写节点地址，如 relay.example.net:21117。'
        const id=node.includes(':')&&!node.endsWith(']')?node:node+':21117'
        if(nodes.has(id))return label+'节点重复，请保留一条规则。'
        nodes.add(id)
        if(url){
          let parsed
          try{parsed=new URL(url)}catch{}
          if(!parsed?.hostname||parsed.port==='0'||!url.startsWith(protocol+'://')||url.startsWith(protocol+':///')||
            /[\s@\\?#\x00-\x1F\x7F]/.test(url)||new TextEncoder().encode(url).length>512)
            return label+'请填写有效的 '+protocol+':// 地址，不含账户、参数或片段。'
        }else if(protocol==='ws'&&Number(id.split(':').at(-1))>65533)return label+'端口加 2 超出范围，请填写自定义地址。'
      }
      return ''
    }
    const relayProtocols={tcp:'原生 TCP',ws:'WS · 中继端口 + 2',wss:'WSS · 443'}
    function RelayRules({device,update,recent}){
      const rules=device.relay_rules
      const add=relay=>update({relay_rules:[...rules,{relay,protocol:'wss'}]})
      const suggestions=recent.filter(node=>!rules.some(r=>r.relay===node)).slice(0,4)
      return h('details',null,h('summary',null,'按中继节点指定协议'+(rules.length?' · '+rules.length:'')),
        hint('按 ID 服务器下发的地址和端口匹配。未列出的节点仍用默认中继协议。'),
        ...rules.map(({relay,protocol,url},i)=>{
          const edit=patch=>update({relay_rules:rules.map((r,j)=>i===j?{...r,...patch}:r)})
          return h('div',{key:i,className:'nt-entry'},
            h('div',{className:'nt-grid'},
              field('节点地址',relay,v=>edit({relay:v.trim()}),{placeholder:'relay.example.net:21117',maxLength:300}),
              select('节点协议',protocol,v=>edit({protocol:v,url:''}),relayProtocols)),
            protocol!=='tcp'&&field('自定义地址（可选）',url||'',url=>edit({url}),{maxLength:512,
              placeholder:protocol==='wss'?'默认使用此节点的 443 /ws/relay':'默认使用中继端口 + 2 /ws/relay'}),
            row(button('移除规则',()=>update({relay_rules:rules.filter((_,j)=>i!==j)}))))
        }),
        rules.length<64?row(button('添加节点',()=>add('')),
          !!suggestions.length&&hint('最近使用'),...suggestions.map(node=>button(node,()=>add(node)))):
          hint('已达 64 条规则上限。'))
    }
    function Network({device,update,host=false,recent=[]}){
      const route=device.route||'auto',protocol=device.protocol||'auto'
      const path=protocol==='wss'?'WSS 信令':route==='relay'?'仅中继':route==='direct'||route==='tcp'?'仅直连':'自动'
      const error=networkError(device)
      return h('details',null,h('summary',null,'连接方式 · '+path+(error?' · 请检查配置':'')),
        h('div',{className:'nt-grid nt-space'},
          !host&&select('路径',protocol==='wss'?'relay':route,route=>update({route,protocol:'auto'}),
            {auto:'自动',direct:'仅直连',relay:'仅中继',tcp:'TCP 直连'}),
          select('传输协议',protocol,protocol=>update(host?{protocol}:{protocol,route:protocol==='wss'?'relay':protocol!=='auto'?'direct':'auto'}),
            {auto:'自动',quic:'QUIC',tcp:'TCP',kcp:'KCP',webrtc:'WebRTC',wss:'WSS 信令 · 仅中继'}),
          select('地址族',device.ip_family||'auto',ip_family=>update({ip_family}),{auto:'自动',ipv4:'IPv4',ipv6:'IPv6'}),
          field('WSS 信令网关',device.wss||'',wss=>update({wss}),{placeholder:'wss://gateway.example.net'}),
          !host&&relayField(device,update),
          select('默认中继协议',device.relay_protocol,relay_protocol=>update({relay_protocol}),
            {auto:'自动 · 跟随 ID 服务器',...relayProtocols})),
        device.relay&&row(hint(device.relay_mode==='fixed'?'仅使用指定中继。':'保留原配置的固定中继。'),
          button('改用自动分配',()=>update({relay:'',relay_mode:'auto'}))),
        hint('默认使用原生 TCP。选择 WSS 信令后，中继默认也使用 WSS。HTTPS API 地址不会改变连接方式。'),
        h(RelayRules,{device,update,recent}),
        error&&h('p',{role:'alert'},error))
    }
    function Lend({tools,lend,update}){
      const choices=new Map(tools.map(t=>[t.id,t.name]))
      for(const id of lend)if(!choices.has(id))choices.set(id,id+' · 暂不可用')
      return h('details',null,
        h('summary',null,'向这台主机出借工具 · '+(lend.length?lend.length+' 项':'关闭')),
        hint('被控端确认后可在当前会话使用。断开即停用，保留设置。凭据留在本机。'),
        !choices.size&&hint('本机还没有可出借的工具。'),
        ...[...choices].map(([id,name])=>h('div',{key:id,className:'nt-space'},
          check(name,lend.includes(id),on=>update(on?[...lend,id]:lend.filter(v=>v!==id))))))
    }
    function Connect({data:d,busy,run,open,initial}){
      const empty={peer:'',name:'',lend:[],route:'auto',...networkDefaults(d.profile)}
      const pick=f=>f?{...empty,...f,...networkDefaults(f)}:empty
      const [device,D]=useState(()=>pick(initial)),[password,P]=useState(''),[otp,O]=useState('')
      const [paste,T]=useState(''),[importing,V]=useState(false),[error,E]=useState('')
      const update=patch=>D(prev=>({...prev,...patch}))
      function choose(f){D(pick(f));E('');P('');O('');T('');V(false)}
      const favorites=d.favorites||[],remotes=d.remotes||[]
      const peer=device.peer.trim()
      const valid=!!(d.profile||device.server&&device.key)&&/^[\w-]{6,64}$/.test(peer)&&!networkError(device)
      const fields={...device,peer,name:(device.name||'').trim()}
      async function parse(){
        try{choose((await call('parseInvite',{text:paste.trim()})).favorite)}
        catch{E('无法识别邀请，请使用 NekoTunnel 配对链接。')}
      }
      async function save(){
        const result=await run('favorite',fields)
        if(result?.favorite)D(pick(result.favorite))
      }
      async function connect(){
        const result=run('connect',{...fields,password,otp})
        P('');O('')
        const connected=await result
        if(connected?.hostKey)update({hostKey:connected.hostKey,...(device.lend?.length?{id:connected.id}:{})})
      }
      return h('div',null,
        ...remotes.map(x=>h(Connected,{key:x.id,remote:x,busy,run,open})),
        h('div',{className:'nt-pane'},
          row(h('strong',null,'连接设备'),button(importing?'返回填写':'粘贴邀请',()=>{V(!importing);E('')},busy)),
          importing?h('div',null,
            h('textarea',{value:paste,rows:3,spellCheck:false,'aria-label':'邀请链接',placeholder:'粘贴 NekoTunnel 邀请链接',onChange:e=>T(e.target.value)}),
            button('识别并核对',parse,busy||!paste.trim(),true),error&&h('p',{role:'alert'},error)):
          h('div',{className:'nt-form'},
            (favorites.length>0||device.hostKey)&&row(...favorites.map(f=>h('button',{key:f.id,type:'button','aria-pressed':device.id===f.id,
              disabled:busy,onClick:()=>choose(f)},f.name||f.peer)),button('新设备',()=>choose(empty),busy)),
            h('div',{className:'nt-grid'},
              field('远端设备 ID',device.peer,v=>update({peer:v}),{readOnly:!!device.hostKey||!!device.id}),
              field('备注',device.name||'',name=>update({name}),{placeholder:'例如 Debian 开发机'})),
            hint((d.profile?.controller?'本机主控 ID · '+d.profile.controller+'　':'')+'服务器 · '+(device.server||d.profile?.server||'请粘贴邀请或配置服务器')),
            device.hostKey&&h('details',null,h('summary',null,'核对已绑定的设备和服务器'),
              hint('设备公钥'),h('code',null,device.hostKey),hint('服务器公钥'),h('code',null,device.key||d.profile?.key)),
            h('div',{className:'nt-grid'},
              field('密码（留空申请批准）',password,P,{type:'password',autoComplete:'new-password'}),
              field('二次验证码（可选）',otp,O,{inputMode:'numeric',maxLength:6})),
            h(Network,{device,update,recent:recentNodes(d,device.server||d.profile?.server,device.key||d.profile?.key)}),
            h(Lend,{tools:d.tools||[],lend:device.lend||[],update:lend=>update({lend})}),
            row(button('连接',connect,busy||!valid,true),button(device.id?'保存更改':'收藏设备',save,busy||!valid),
              device.id&&button('移除收藏',async()=>{
                if(confirm('移除收藏及出借偏好，同时断开该设备？')&&await run('unfavorite',{id:device.id}))choose(empty)
              },busy)))))
    }
    function ManagedItem({entry:x,run,busy,items}){
      const [name,N]=useState(x.name||''),[extra,A]=useState(x.extra||[]),[blocked,B]=useState(x.blocked||[])
      const [query,Q]=useState(''),[expanded,V]=useState(false)
      const active=x.sessions||[]
      const allowed=x.online&&x.enabled?new Set([...active,...x.extra].filter(id=>!x.blocked.includes(id))).size:0
      const choices=expanded?[...new Set([...active,...extra,...blocked,...Object.keys(items)])].filter(id=>{
        const s=items[id]
        if((s?.parentId||s?.blank)&&![active,extra,blocked].some(group=>group.includes(id)))return false
        return [s?.title,s?.displayTitle,s?.cwd,id].join(' ').toLowerCase().includes(query.trim().toLowerCase())
      }):[]
      function setRule(id,rule){
        A(prev=>rule==='allow'?[...prev,id]:prev.filter(s=>s!==id))
        B(prev=>rule==='deny'?[...prev,id]:prev.filter(s=>s!==id))
      }
      const change=(op,props={})=>run('managed',{op,id:x.id,...props})
      return h('article',{className:'nt-entry'},
        row(h('strong',null,x.name),h('span',{className:x.online?'nt-live':''},x.online?'在线':'来源已离线'),
          h('span',null,!x.approved?'等待确认':!x.enabled?'已停用':'已允许')),
        hint('提供方 · '+x.source+'　可用会话 · '+allowed),
        !!x.sentFrom?.length&&hint('最近一轮由此设备发起 · '+x.sentFrom.map(id=>items[id]?.title||id.slice(0,8)).join('、')),
        row(!x.approved?button('确认接收',()=>change('approve'),busy,true):
          button(x.enabled?'停用':'启用',()=>change(x.enabled?'disable':'enable'),busy),
          button('移除',()=>{if(confirm('移除该托管项并撤销使用许可？'))change('remove')},busy)),
        h('details',{onToggle:e=>V(e.currentTarget.open)},h('summary',null,'调整本机使用范围'),
          h('div',{className:'nt-form nt-space'},
            field('本机显示名称',name,N,{maxLength:100}),
            hint('默认只允许提供方在此连接中打开的会话。额外允许的会话也需要提供方在线。'),
            field('筛选本机会话',query,Q,{type:'search',placeholder:'按标题、路径或 ID 搜索'}),
            h('div',{className:'nt-rules'},...choices.map(id=>{
              const s=items[id],title=s?.title||s?.displayTitle||'未命名会话'
              return h('div',{key:id,title:id},
                select(title+' · '+id.slice(0,8),blocked.includes(id)?'deny':extra.includes(id)?'allow':'auto',rule=>setRule(id,rule),
                  {auto:active.includes(id)?'按连接 · 已打开':'按连接',allow:'额外允许',deny:'禁止使用'}))
            }),!choices.length&&hint(query?'没有匹配的会话。':'暂无可用会话。')),
            row(button('保存本机规则',()=>change('edit',{name:name.trim(),extra,blocked}),busy||!name.trim())))))
    }
    function Managed({data:d,busy,run,sessions}){
      const [items,I]=useState({})
      useEffect(()=>{
        if(!sessions)return
        const update=()=>I(sessions.list.getSnapshot().byId||{})
        update()
        return sessions.list.subscribe(update)
      },[sessions])
      return h('div',{className:'nt-pane'},h('strong',null,'由其他设备托管的工具'),
        hint('提供方持有连接配置和凭据。本机可以拒绝、停用或移除，离线不影响原有会话。'),
        !d.managed?.length&&hint('尚无托管工具。'),
        ...(d.managed||[]).map(x=>h(ManagedItem,{key:x.id,entry:x,busy,run,items})))
    }
    // The shell remains mounted when the settings dialog is closed. Do not
    // fetch Host credentials here or request OS notification permissions.
    function ApprovalNotice(){
      const [items,set]=useState([]),[working,W]=useState(false),[failure,F]=useState(null)
      const seq=useRef(0)
      async function refresh(){
        const n=++seq.current
        if(document.hidden){set([]);return}
        try{
          const {pending}=await call('notices')
          if(n===seq.current)set(pending)
        }catch{if(n===seq.current)set([])}
      }
      useEffect(()=>{
        if(!['localhost','127.0.0.1'].includes(location.hostname))return
        let timer
        const poll=async()=>{
          clearTimeout(timer)
          if(document.hidden){seq.current++;set([]);return}
          timer=setTimeout(poll,2000)
          await refresh()
        }
        poll()
        document.addEventListener('visibilitychange',poll)
        return ()=>{seq.current++;clearTimeout(timer);document.removeEventListener('visibilitychange',poll)}
      },[])
      const item=items[0]
      if(!item)return null
      async function decide(action){
        W(true);F(null)
        try{await call(action,{id:item.id})}
        catch{F(item.id)}
        finally{await refresh();W(false)}
      }
      return h('aside',{key:item.id,className:'nt-config nt-notice',role:'region','aria-label':'NekoTunnel 接入申请'},
        row(h('h3',{role:'alert'},'NekoTunnel · 接入申请'+(items.length>1?' ('+items.length+')':'')),
          h('span',null,Math.max(0,60-item.age_secs)+' 秒')),
        h('strong',null,'主控 ID · '+(item.client_id||'未知')),
        hint('同意后，该设备能操作本机 Harness、修改文件和执行命令。'),
        h('details',null,h('summary',null,'核对设备公钥'),h('code',null,item.key)),
        failure===item.id&&hint('操作未确认，请核对申请状态。'),
        row(button('拒绝',()=>decide('deny'),working),item.client_id&&button('同意并记住',()=>decide('approve_remember'),working),
          button('同意此次接入',()=>decide('approve'),working,true)))
    }
    const panelId='nekotunnel-projects'
    const frameMessage='nekotunnel.workspace.v1'
    function localProjects(workspaces,sessions){
      const projects=workspaces.list.getSnapshot(),index=sessions.list.getSnapshot()
      if(projects.phase!=='ready'||index.phase!=='ready')return null
      const seen=new Set()
      function collect(ids){
        return ids.flatMap(id=>{
          const s=index.byId[id]
          if(!s||s.parentId||s.blank)return []
          seen.add(id)
          return [{id,title:s.title||s.displayTitle||'未命名会话',archived:projects.archivedSessionIds?.includes(id)}]
        })
      }
      const list=projects.items.map(p=>({id:p.workspaceId,path:p.path,name:p.title,sessions:collect(p.sessionIds)}))
      const others=collect(index.ids.filter(id=>!seen.has(id)))
      if(others.length)list.push({id:'',name:'其他会话',path:'',sessions:others})
      return list
    }
    // Only a real user gesture in the native view can extend lending to a
    // different session. Initial restoration and passive index updates don't.
    function nativeSelection(list,signal,report){
      let gesture
      const current=()=>Object.values(list.getSnapshot().byId).find(s=>s.retainedBy?.mainView)?.id
      function arm(event){
        if(!event.isTrusted)return
        gesture={from:current(),until:performance.now()+10000}
      }
      for(const type of ['click','keydown'])window.addEventListener(type,arm,{capture:true,signal})
      const stop=list.subscribe(()=>{
        if(!gesture?.from||performance.now()>gesture.until)return
        const id=current()
        if(!id||id===gesture.from)return
        gesture=null
        report(id)
      })
      signal.addEventListener('abort',stop,{once:true})
      return ()=>{gesture=null}
    }
    // Runs only inside the target's isolated origin. The parent cannot call
    // arbitrary navigation, shell or settings methods through this adapter.
    function installTarget(ctx){
      ctx.inject(['uiWorkspace','layout','workspaces','sessions'],scope=>{
        const abort=new AbortController()
        const {signal}=abort
        async function start(){
          const res=await fetch('/__neko/target',{credentials:'same-origin',cache:'no-store',redirect:'error',signal})
          if(res.status!==200)return
          const target=await res.json()
          if(signal.aborted)return
          const parentOrigin=target.parentOrigin
          const embedded=target.embedded===true&&window.parent!==window&&
            /^http:\/\/(localhost|127\.0\.0\.1):\d+$/.test(parentOrigin)
          if(target.embedded&&!embedded)return
          // The Host can finish authenticating before the two index streams
          // deliver their baselines. An early openWorkspace would race the
          // initial UI restore, or create the session in the wrong workspace.
          await Promise.all([scope.workspaces.list,scope.sessions.list].map(source=>new Promise(resolve=>{
            let off
            const done=()=>{off?.();signal.removeEventListener('abort',done);resolve()}
            const check=()=>{if(source.getSnapshot().phase==='ready')done()}
            signal.addEventListener('abort',done,{once:true})
            off=source.subscribe(check)
            check()
          })))
          if(signal.aborted)return
          const reply=(kind,seq,sessionId)=>{
            if(embedded&&!signal.aborted)window.parent.postMessage({channel:frameMessage,kind,seq,sessionId},parentOrigin)
          }
          let last=-1
          const confirm=(id,fn)=>scope.sessions.using(id,{source:'nekoWorkspace',signal},fn)
          const disarm=embedded&&nativeSelection(scope.sessions.list,signal,id=>{
            const seq=last
            void confirm(id,()=>{
              if(seq===last&&scope.sessions.list.getSnapshot().byId[id]?.retainedBy?.mainView)reply('selected',seq,id)
            }).catch(()=>{})
          })
          async function navigate(t,seq){
            if(!Number.isSafeInteger(seq)||seq<=last)return
            last=seq
            if(embedded)disarm()
            try{
              const name=t.sessionId||t.workspaceId
              if(name!=null&&(typeof name!=='string'||!name||name.length>512))return
              if(!name){reply('shown',seq);return}
              if(t.sessionId&&!scope.sessions.list.getSnapshot().byId[t.sessionId])await scope.sessions.refresh()
              if(signal.aborted||last!==seq)return
              if(t.sessionId&&!scope.sessions.list.getSnapshot().byId[t.sessionId])throw Error('Session unavailable')
              // openWorkspace may yield its pending navigation to the initial
              // layout restore. Connect first so only our latest request can
              // select a session or acknowledge a newly created one.
              const id=t.sessionId||await scope.uiWorkspace.connectWorkspace(t.workspaceId)
              if(signal.aborted||last!==seq)return
              await confirm(id,()=>{
                if(signal.aborted||last!==seq)return
                scope.uiWorkspace.openSession(id)
                reply('shown',seq,id)
              })
            }catch{reply('failed',seq)}
          }
          if(embedded){
            if(!document.querySelector('[data-sidebar-drawer],[data-sidebar-collapsed]')&&document.querySelector('[data-rightbar-col]'))scope.layout.toggleSidebar()
            window.addEventListener('message',e=>{
              if(e.source!==window.parent||e.origin!==parentOrigin||e.data?.channel!==frameMessage||e.data.kind!=='open')return
              void navigate(e.data,e.data.seq)
            },{signal})
            reply('ready',0)
          }
          await navigate(target,0)
        }
        scope.effect(()=>{void start().catch(()=>{});return ()=>abort.abort()},'NekoTunnel: workspace navigation')
      })
    }
    const historyErrors={denied:'没有读取此会话的权限。',missing:'远端已找不到此会话。',unsupported:'远端不支持此历史接口。',
      offline:'设备已断开，请重新连接。',network:'历史同步中断，已保留读到的内容。'}
    function History({remote,id,onRead}){
      const [page,P]=useState(null),[error,E]=useState(''),[loading,L]=useState(false),[retry,R]=useState(0)
      const params={id:remote.id,generation:remote.generation,sessionId:id}
      const epoch=useRef(0),pane=useRef(null)
      useEffect(()=>{
        const abort=new AbortController()
        epoch.current++
        E('');L(false)
        async function read(){
          const res=await fetch(endpoint,{method:'POST',credentials:'same-origin',redirect:'error',signal:abort.signal,
            headers:{'Content-Type':'application/json','X-NekoTunnel':'1'},body:JSON.stringify({action:'follow',...params})})
          if(!res.ok)throw await res.json()
          const reader=res.body.pipeThrough(new TextDecoderStream()).getReader()
          let tail=''
          for(;;){
            const {done,value}=await reader.read()
            if(done)throw Error()
            if(abort.signal.aborted)return
            const lines=(tail+value).split('\n')
            tail=lines.pop()
            for(const line of lines){
              const item=JSON.parse(line)
              if(item.type==='error')throw item
              const view=pane.current
              const scroll=item.type==='snapshot'||view.scrollHeight-view.scrollTop-view.clientHeight<64
              if(item.type==='snapshot'){P(item);onRead(id)}
              else P(p=>({...p,messages:p.messages.concat(item.messages)}))
              if(scroll)requestAnimationFrame(()=>{if(!abort.signal.aborted)view.scrollTop=view.scrollHeight})
            }
          }
        }
        read().catch(e=>{if(!abort.signal.aborted)E(historyErrors[e.code]||historyErrors.network)})
        return ()=>{epoch.current++;abort.abort()}
      },[retry])
      async function older(){
        const current=epoch.current
        L(true)
        try{
          const data=await call('older',{...params,throughSeq:page.cursor,beforeSeq:page.before})
          if(epoch.current!==current)return
          const view=pane.current,top=view.scrollTop,height=view.scrollHeight
          P(p=>({...p,more:data.more,before:data.before,messages:data.messages.concat(p.messages)}))
          requestAnimationFrame(()=>{view.scrollTop=top+view.scrollHeight-height})
        }catch(e){if(epoch.current===current)E(historyErrors[e.code]||historyErrors.network)}
        finally{if(epoch.current===current)L(false)}
      }
      return h('section',{className:'nt-history',ref:pane},
        hint('通过主控查看 · 只读历史。继续对话、文件和终端需要访问主控的本机工作区。'),
        error&&row(h('span',{role:'alert'},error),button('重新同步',()=>R(n=>n+1))),
        !page&&!error&&hint('正在读取历史…'),
        page?.more&&button('加载更早的消息',older,loading),
        page&&!page.messages.length&&hint('此页没有文字消息。'),
        ...((page?.messages||[]).map(m=>h('article',{key:m.seq},h('strong',null,m.role==='user'?'用户':'助手'),
          h('p',null,m.text||'（非文字消息）')))))
    }
    function RemoteFrame({remote,target,onSession,onReload,offline,manage}){
      const frame=useRef(null),request=useRef(null),ready=useRef(false)
      const session=useRef(onSession)
      session.current=onSession
      const [phase,set]=useState('opening'),[name]=useState(()=>'nt-'+crypto.randomUUID())
      const [error,E]=useState('')
      const current=useRef(target)
      current.current=target
      function send(t){
        const job=request.current
        if(!ready.current||!job||job.target===t)return
        job.target=t;job.seq++
        set('opening');E('')
        frame.current.contentWindow.postMessage({...t,seq:job.seq,channel:frameMessage,kind:'open'},job.origin)
      }
      useEffect(()=>{
        let active=true
        function receive(e){
          const job=request.current,msg=e.data
          if(!job||e.source!==frame.current?.contentWindow||e.origin!==job.origin||msg?.channel!==frameMessage)return
          if(msg.kind==='ready'){
            ready.current=true;send(current.current)
          }
          if(msg.seq!==job.seq)return
          if(msg.kind==='selected'){
            if(!ready.current||job.handled!==job.seq||msg.sessionId===job.selection)return
          }else{
            if(job.handled===msg.seq)return
            if(msg.kind==='failed'){set('failed');return}
            if(msg.kind!=='shown')return
            if(job.target.sessionId&&msg.sessionId!==job.target.sessionId)return
            if(job.target.workspaceId&&!msg.sessionId)return
            job.handled=msg.seq;set('shown')
            if(!job.target.sessionId&&!job.target.workspaceId)return
          }
          if(typeof msg.sessionId==='string'&&msg.sessionId&&msg.sessionId.length<=180){
            job.selection=msg.sessionId
            session.current(msg.sessionId)
            call('scope',{id:remote.id,generation:remote.generation,sessionId:msg.sessionId}).catch(()=>{if(active&&job.seq===msg.seq)E('会话已打开，工具托管状态未确认。')})
          }
        }
        window.addEventListener('message',receive)
        async function launch(){
          if(offline)return
          const local=await reachable(remote)
          if(!active)return
          if(!local){set('forwarded');return}
          const t=current.current
          const result=await call('launch',{id:remote.id,generation:remote.generation,...t,embedded:true})
          if(!active)return
          if(result.origin!==remote.origin)throw Error('Workspace changed')
          request.current={origin:result.origin,seq:0,target:t}
          launchForm(result,name)
        }
        void launch().catch(()=>{if(active)set('failed')})
        return ()=>{active=false;ready.current=false;request.current=null;window.removeEventListener('message',receive)}
      },[remote.id,remote.origin,name,offline])
      useEffect(()=>{send(target)},[target])
      useEffect(()=>{
        if(offline||phase!=='opening')return
        const timer=setTimeout(()=>set('slow'),12000)
        return ()=>clearTimeout(timer)
      },[phase,target,offline])
      async function separate(){
        try{launchForm(await call('launch',{id:remote.id,generation:remote.generation,...target}))}
        catch{E('打开失败，请检查连接。')}
      }
      return h('section',{className:'nt-view'},
        offline?row(h('strong',null,'此设备已断开'),button('管理连接',manage)):
          phase==='forwarded'&&!target.sessionId&&row(hint('此浏览器无法访问主控的本机工作区，可直接选择左侧会话查看历史。'),button('重试',onReload)),
        ['slow','failed','forwarded'].includes(phase)&&target.sessionId&&h(History,{key:target.sessionId,id:target.sessionId,remote,onRead:onSession}),
        !offline&&(phase==='failed'||phase==='slow'||error)&&row(
          h('span',{role:'status'},error||'未能确认工作区已打开。'),button('重试',onReload),button('新标签打开',separate)),
        !offline&&phase==='opening'&&hint('正在打开 '+(remote.name||remote.peer)+'…'),
        !offline&&h('iframe',{className:'nt-frame',style:{display:['slow','failed','forwarded'].includes(phase)?'none':undefined},name,ref:frame,title:'远程工作区 · '+(remote.name||remote.peer),
          sandbox:'allow-same-origin allow-scripts allow-forms allow-modals allow-downloads allow-popups'}))
    }
    function ProjectGroup({item:x,open,active,canCreate}){
      const [closed,C]=useState(false)
      return h('section',{className:'nt-project'},
        h('div',{className:'nt-heading'},
          h('button',{type:'button',onClick:()=>C(!closed),'aria-expanded':!closed,title:x.path},(closed?'▸ ':'▾ ')+(x.name||x.path)),
          canCreate&&x.id&&h('button',{type:'button','aria-label':'在 '+x.name+' 新建会话',title:'新建会话',onClick:()=>open({workspaceId:x.id})},'＋')),
        !closed&&h('div',null,x.path&&h('small',{title:x.path},x.path),
          ...x.sessions.map(s=>h('button',{type:'button',key:s.id,title:s.title,'aria-pressed':active===s.id,
            onClick:()=>open({sessionId:s.id})},s.title||'未命名会话'))))
    }
    function Instance({remote:x,open,active,local,refresh,search,archive}){
      const [list,L]=useState(null),[error,E]=useState(false)
      const [native,N]=useState(x.id==='local'?true:null)
      useEffect(()=>{
        if(x.id==='local'||x.connecting||x.offline)return
        let disposed=false,timer
        // Browser reachability is independent of the controller's tunnel.
        // Recheck on an explicit refresh, never on each directory poll.
        void reachable(x).then(ok=>{if(!disposed)N(ok)})
        async function load(){
          try{
            if(document.hidden)return
            const data=await call('projects',{id:x.id})
            if(!disposed){L(data.projects);E(false)}
          }catch{if(!disposed)E(true)}
          finally{if(!disposed)timer=setTimeout(load,12000)}
        }
        void load()
        return ()=>{disposed=true;clearTimeout(timer)}
      },[x.id,x.origin,x.connecting,x.offline,refresh])
      const query=search.trim().toLowerCase()
      const items=(x.id==='local'?local:list)?.map(p=>({...p,sessions:p.sessions.filter(s=>
        (archive==='all'||(archive==='archived')===!!s.archived)&&s.title.toLowerCase().includes(query))
      })).filter(p=>p.sessions.length||(!query&&archive!=='archived'))
      return h('section',{className:'nt-host'},
        row(h('strong',null,x.name||x.peer),x.id!=='local'&&h('small',null,x.connecting?'正在连接':x.offline?'已离线':x.path||'已连接'),
          native===false&&h('span',{className:'nt-readonly',title:'浏览器无法访问主控的本机工作区。恢复访问后请刷新。'},'只读历史')),
        x.offline?button('连接该设备',()=>open(x,null)):
        !x.connecting&&h('div',null,
          error&&hint('项目列表暂不可用。'),
          !error&&!items&&hint('加载中…'),
          items&&!items.length&&hint(query?'未找到匹配的会话':'暂无项目'),
          ...(items||[]).map(item=>h(ProjectGroup,{key:item.id?'w:'+item.id:'p:'+item.path,item,active,canCreate:native,open:t=>open(x,t)})),
          x.id!=='local'&&native&&button('打开工作区',()=>open(x,{}))))
    }
    function Projects({services,navigation}){
      const split=useRef(null)
      const [filter,F]=useState(()=>navigation.id||'all'),[dir,D]=useState(null)
      const [search,Q]=useState(()=>navigation.query||''),[searching,B]=useState(()=>!!navigation.query),[archive,H]=useState('active')
      const [target,T]=useState(null),[active,A]=useState(''),[menu,M]=useState(true),[settings,S]=useState(()=>navigation.tab?{tab:navigation.tab}:null)
      const [fault,E]=useState(''),[refresh,R]=useState(0),[reload,L]=useState(0),[local,P]=useState(null)
      useEffect(()=>{
        navigation.id=null;navigation.tab=null;navigation.query=''
        const update=()=>P(localProjects(services.workspaces,services.sessions))
        const stop=services.workspaces.list.subscribe(update),off=services.sessions.list.subscribe(update)
        update()
        return ()=>{stop();off()}
      },[])
      useEffect(()=>{
        let disposed=false,timer
        async function load(){
          try{
            if(document.hidden)return
            const d=await call('directory')
            if(!disposed){D(d);E('')}
          }catch{if(!disposed)E('无法读取实例，请检查本机插件。')}
          finally{if(!disposed)timer=setTimeout(load,4000)}
        }
        void load()
        return ()=>{disposed=true;clearTimeout(timer)}
      },[refresh])
      const devices=[{id:'local',name:'本机'},...(dir?.remotes||[])]
      for(const f of dir?.favorites||[])if(!devices.some(x=>x.id===f.id))devices.push({...f,offline:true})
      const hosts=devices.map(x=>{
        const label=x.name||x.peer
        return x.id!=='local'&&devices.some(y=>y!==x&&(y.name||y.peer)===label)?{...x,name:label+' · '+x.id.slice(0,6)}:x
      })
      const sources={all:'全部（本地与远程）',local:'仅本地',remote:'全部远程'}
      for(const x of hosts.slice(1))sources[x.id]=x.name||x.peer
      if(!sources[filter])sources[filter]='所选设备已离线'
      const remote=target&&hosts.find(x=>x.id===target.host.id&&!x.offline&&!x.connecting&&x.generation===target.host.generation)
      function open(x,t){
        if(x.id==='local'){
          try{
            if(t.sessionId)services.uiWorkspace.openSession(t.sessionId)
            else services.uiWorkspace.openWorkspace(t.workspaceId).catch(()=>E('本机会话未能打开。'))
          }
          catch{E('本机会话未能打开。')}
        }else if(!t)S({id:x.id})
        else{T({host:x,t});if(split.current?.clientWidth<=660)M(false)}
      }
      function show(id){S(null);R(v=>v+1);F(id||'all');M(true)}
      if(settings)return h('div',{className:'nt-config nt-devices'},row(button('返回项目',()=>{S(null);R(v=>v+1)})),
        h(Panel,{initial:settings.id,tab:settings.tab,open:show,sessions:services.sessions}))
      return h('div',{className:'nt-config nt-work'},
        h('header',{className:'nt-bar'},
          row(button(menu?'收起项目':'展开项目',()=>M(!menu)),h('strong',null,remote?.name||target?.host.name||target?.host.peer||'项目与会话')),
          row(button('刷新',()=>R(v=>v+1)),button('管理设备',()=>S({})))),
        fault&&h('p',{role:'alert'},fault),
        h('div',{className:'nt-split',ref:split},
          menu&&h('aside',{className:'nt-tree'},
            h('div',{className:'nt-filter'},
              select('会话来源',filter,F,sources),
              row(select('归档',archive,H,{active:'隐藏已归档',all:'显示全部',archived:'仅已归档'}),
                button(searching?'清除搜索':'搜索标题',()=>{Q('');B(!searching)})),
              searching&&field('会话标题',search,Q,{type:'search',autoFocus:true,placeholder:'搜索会话标题'})),
            ...hosts.filter(x=>filter==='all'||filter===x.id||(filter==='remote'&&x.id!=='local')).map(x=>
              h(Instance,{key:x.id+':'+(x.generation||''),remote:x,search,archive,
                local,open,active:remote?.id===x.id&&active?.generation===x.generation?active.id:'',refresh}))),
          target?h(RemoteFrame,{key:target.host.generation+':'+reload,remote:remote||target.host,offline:!remote,
            manage:()=>S({id:target.host.id}),target:target.t,onSession:id=>A({id,generation:target.host.generation}),onReload:()=>L(n=>n+1)}):
          h('section',{className:'nt-blank'},h('h3',null,'选择项目或会话'),
            hint('选择会话查看消息。在支持新建的项目旁选择 ＋，即可在对应实例新建会话。'),
            button('连接远端',()=>S({}),false,true))))
    }
    function Panel({tab:initialTab='connect',initial,open,sessions}){
      const [data,D]=useState(null),[tab,T]=useState(initialTab),[busy,B]=useState(false),[error,E]=useState('')
      const [invite,prepare]=useState(null)
      const life=useRef(0),seq=useRef(0),ops=useRef(0)
      async function refresh(){
        const n=++seq.current
        try{
          const d=await call('status')
          if(n===seq.current)D(d)
        }catch{if(n===seq.current)E('无法读取本机 NekoTunnel 状态，请在本机打开设置。')}
      }
      useEffect(()=>{
        life.current++
        refresh()
        const t=setInterval(()=>{if(!document.hidden)refresh()},3000)
        return ()=>{life.current++;seq.current++;clearInterval(t)}
      },[])
      async function run(action,args){
        const gen=life.current
        ++ops.current;B(true);E('')
        try{
          const result=await call(action,args)
          if(action==='save')T('connect')
          return result
        }catch(err){
          if(gen===life.current)E(err.code==='host_key_mismatch'?'设备公钥已变化，已阻止连接。请与机主核对公钥，再重新配对。':
            action==='save'?'保存失败，请检查服务器地址和公钥，并确认已停止共享。':
            action==='connect'?'连接未完成，请核对设备 ID、绑定公钥、网络和审批结果。':
            action==='policy'?'保存失败，请检查主控 ID。启用白名单时至少需要一个有效 ID。':
            action==='legacy'?'未保存，请检查共享目录是否存在、登录策略是否兼容，并确认已停止共享。':
            action==='start'?'共享未启动，请核对服务器、公钥和网络。':'操作未完成，请核对设备状态和权限。')
        }finally{
          --ops.current
          if(gen===life.current){await refresh();B(ops.current>0)}
        }
      }
      if(!data)return error?h('p',{role:'alert'},error):hint('正在读取设备…')
      const paired=invite||data.favorites?.length||data.remotes?.length
      const current=tab==='managed'||data.profile||(tab==='connect'&&paired)?tab:'server'
      const tabs={connect:'连接远端',share:'共享本机',server:'服务器',managed:'托管工具'}
      if(!data.profile)delete tabs.share
      const View={connect:Connect,share:Share,server:Server,managed:Managed}[current]
      return h('section',{className:'nt-config','aria-label':'NekoTunnel'},
        row(h('h3',null,'NekoTunnel'),h('span',{className:data.sharing?'nt-live':''},data.sharing?'正在共享':data.external?'独立运行时':'共享已关闭')),
        data.profile||paired?row(...Object.entries(tabs).map(([value,label])=>
          h('button',{key:value,type:'button','aria-pressed':value===current,onClick:()=>{T(value);E('')}},
            label+(value==='share'&&data.pending?.length?' ('+data.pending.length+')':'')))):hint('初次使用，可直接粘贴配对邀请或填写服务器。'),
        h(View,{data,profile:data.profile,initial:invite||data.favorites?.find(x=>x.id===initial),prepare,busy,run,open,sessions,
          connect:device=>{prepare(device);T('connect')}}),
        error&&h('p',{role:'alert'},error))
    }
    function PanelIcon({size=18}){
      return h('svg',{width:size,height:size,viewBox:'0 0 24 24',fill:'none',stroke:'currentColor',strokeWidth:1.7,strokeLinecap:'round','aria-hidden':true},
        h('rect',{x:2,y:3,width:15,height:13,rx:2}),h('rect',{x:13,y:9,width:9,height:12,rx:2,fill:'var(--dsw-specific-sidebar-fill,Canvas)'}),
        h('path',{d:'M6 20h4m-2-4v4m9-2h1'}))
    }
    return {inject:['slots'],apply(ctx){
      if(/^nt-[a-f0-9]+\.localhost$/.test(location.hostname)){installTarget(ctx);return}
      if(!['localhost','127.0.0.1'].includes(location.hostname))return
      const navigation={}
      const slot=window.dshDesktop?'settings.section':'settings.remoteConnection.extensions'
      ctx.slots.inject(slot,()=>ctx.slots.register({name:slot,id:'nekotunnel',order:30,label:()=>'NekoTunnel'},
        ({close})=>h(Panel,{sessions:navigation.sessions,open:navigation.open&&((id)=>{close?.();navigation.open(id)})})))
      ctx.slots.inject('shell.overlay',()=>ctx.slots.register({name:'shell.overlay',id:'nekotunnel-approval'},ApprovalNotice))
      ctx.inject(['uiWorkspace','workspaces','sessions','layout'],scope=>{
        const services={uiWorkspace:scope.uiWorkspace,workspaces:scope.workspaces,sessions:scope.sessions}
        navigation.sessions=services.sessions
        scope.slots.inject('main',()=>scope.slots.register({name:'main',key:panelId},()=>h(Projects,{services,navigation})))
        scope.slots.inject('sidebar.panellist',()=>scope.slots.register({name:'sidebar.panellist',id:panelId,order:20,label:()=>'项目与会话'},PanelIcon))
        navigation.open=(id,tab,query='')=>{
          navigation.query=query
          navigation.id=id
          navigation.tab=tab
          scope.layout.selectPanel(panelId)
        }
        const item='sidebar.workspaces.session.menu.item',header='sidebar.workspaces.header.action'
        scope.slots.inject(item,()=>scope.slots.register({name:item,id:'nekotunnel-search',order:520},
          ({displayTitle,useMenuOpenState})=>{
            const [,setOpen]=useMenuOpenState()
            return h('button',{type:'button',role:'menuitem',onClick:()=>{
              setOpen(false);navigation.open(null,null,displayTitle)
            }},displayTitle?'在所有设备搜索同名会话':'浏览其他设备的会话')
          }))
        scope.slots.inject(header,()=>scope.slots.register({name:header,id:'nekotunnel-projects',order:520},
          ()=>h('button',{type:'button',title:'项目与会话','aria-label':'查看所有设备的会话',onClick:()=>navigation.open()},h(PanelIcon,{}))))
        scope.effect(()=>()=>{delete navigation.open;delete navigation.sessions},'NekoTunnel: project navigation')
        // The built-in connectors.custom is single-occupant. Use the additive
        // connector action on 0.3, or an installed section on 0.4.
        scope.slots.inject('connectors.actions',()=>scope.slots.register({name:'connectors.actions',id:'nekotunnel-managed',order:20},
          ()=>button('托管工具',()=>navigation.open(null,'managed'))))
      })
      ctx.inject(['pluginSections'],scope=>{
        const id='nekotunnel-managed'
        const snapshot={label:'来自其他设备',entries:[{id:'managed',label:'托管工具'}]}
        scope.effect(()=>scope.pluginSections.register({id,order:10,source:{getSnapshot:()=>snapshot,subscribe:()=>()=>{}}}),
          'NekoTunnel: managed tools section')
        scope.slots.inject('plugins.section.detail',()=>scope.slots.register({name:'plugins.section.detail',key:id},
          ()=>h('div',{className:'nt-config nt-devices'},h(Panel,{tab:'managed',sessions:navigation.sessions}))))
      })
    }}
  },
  meta:()=>({stylesheets:{'settings.css':{text:()=>`
    .nt-config{border-top:1px solid var(--dsw-alias-border-l2,#8884);padding:20px 0;container-type:inline-size;color:inherit;text-align:start;font-size:14px}
    .nt-config h3{margin:0 auto 0 0;font-size:17px;font-weight:600}
    .nt-config .nt-row,.nt-config .nt-check{display:flex;align-items:center;gap:10px;flex-wrap:wrap}
    .nt-config .nt-row+.nt-row{margin-top:16px}
    .nt-config .nt-pane,.nt-config .nt-entry{display:grid;gap:14px;margin-top:14px}
    .nt-config .nt-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(235px,100%),1fr));gap:14px}
    .nt-config .nt-pane,.nt-config .nt-entry{padding:16px;background:color-mix(in srgb,currentColor 4%,transparent);border-radius:14px}
    .nt-config label{display:grid;gap:7px;font-size:13px;min-width:0}
    .nt-config :is(input:not([type=checkbox]),select,textarea,button){min-width:0;font:inherit;color:inherit;background:transparent;border:1px solid var(--dsw-alias-border-l2,#8885);border-radius:9px;padding:8px 11px}
    .nt-config :is(input:not([type=checkbox]),textarea,select){width:100%;box-sizing:border-box}
    .nt-config summary,.nt-config button{cursor:pointer}.nt-config button:disabled{opacity:.5;cursor:default}
    .nt-config button:not(:disabled,[aria-pressed=true],.nt-main):hover{background-color:color-mix(in srgb,currentColor 8%,transparent)}
    .nt-config button:is([aria-pressed=true],.nt-main):not(:disabled):hover{color:#fff;background-color:#284799}
    .nt-config button[aria-pressed=true],.nt-config button.nt-main:not(:disabled){color:#fff;background:#3459ba;border-color:#3459ba}
    .nt-config code{overflow-wrap:anywhere;font-size:14px}.nt-config .nt-live{color:#188457}
    .nt-config p{margin:0;line-height:1.6}.nt-config>p{margin-top:10px}.nt-config .nt-hint{opacity:.76;font-size:13px}
    .nt-config [role=alert]{color:#cc493b}
    .nt-config.nt-notice{position:fixed;left:18px;bottom:18px;z-index:1000;pointer-events:auto;box-sizing:border-box;width:min(356px,calc(100vw - 36px));max-height:calc(100dvh - 36px);overflow:auto;display:grid;gap:10px;padding:18px;background:Canvas;color:CanvasText;color-scheme:light dark;border:1px solid #8885;border-radius:16px;box-shadow:0 6px 30px #0003}
    .nt-notice h3[role=alert]{color:inherit;font-size:15px}
    .nt-notice .nt-row:last-child{justify-content:flex-end}
    .nt-notice code{display:block;margin-top:6px;font-size:12px}
    .nt-config .nt-qr{width:min(290px,100%);height:auto;justify-self:center;background:white;padding:10px;border-radius:12px;box-sizing:border-box}
    .nt-config .nt-form{display:grid;gap:14px;min-width:0}
    .nt-config .nt-rules{display:grid;gap:8px;max-height:260px;overflow:auto}
    .nt-config .nt-rules label{grid-template-columns:minmax(0,1fr) minmax(125px,35%);align-items:center;overflow-wrap:anywhere}
    .nt-config .nt-space{margin-top:12px}
    .nt-config :is(.nt-row,.nt-entry,.nt-pane,.nt-grid)>*{min-width:0;overflow-wrap:anywhere}
    .nt-config select option{background:Canvas;color:CanvasText}
    .nt-config.nt-work,.nt-config.nt-devices{display:flex;flex:1;flex-direction:column;min-height:0;min-width:0;overflow:auto;padding:0;border:0}
    .nt-config.nt-devices{padding:20px clamp(12px,4%,40px);gap:12px}
    .nt-work .nt-bar{display:flex;align-items:center;justify-content:space-between;gap:8px;flex-wrap:wrap;padding:12px 16px;border-bottom:1px solid var(--dsw-alias-border-l2,#8884)}
    .nt-work .nt-bar button,.nt-work .nt-tree button{padding:6px 9px;font-size:13px}
    .nt-work .nt-split{display:flex;flex:1;min-height:0;min-width:0}
    .nt-work .nt-tree{flex:0 0 clamp(210px,28%,340px);overflow:auto;padding:12px;box-sizing:border-box;background:var(--dsw-specific-sidebar-fill,transparent);border-right:1px solid var(--dsw-alias-border-l2,#8884)}
    .nt-work .nt-host{padding:14px 0 8px;overflow-wrap:anywhere}
    .nt-work .nt-readonly{border:1px solid #8886;border-radius:5px;padding:2px 6px;font-size:12px}
    .nt-work .nt-filter{display:grid;gap:8px}
    .nt-work .nt-filter label{display:flex;align-items:center;gap:8px;font-size:13px}
    .nt-work .nt-filter :is(input,select){min-width:0;flex:1;padding:6px}
    .nt-work .nt-host+.nt-host{border-top:1px solid var(--dsw-alias-border-l2,#8884)}
    .nt-work .nt-host .nt-row{justify-content:space-between;margin-bottom:8px}
    .nt-work .nt-project{margin:4px 0 10px}
    .nt-work .nt-project button,.nt-work .nt-project small{display:block;text-align:start;width:100%;text-overflow:ellipsis;white-space:nowrap;overflow:hidden;border:0}
    .nt-work .nt-project small{padding:0 9px 6px;opacity:.72;box-sizing:border-box}
    .nt-work .nt-project button{padding-left:18px}
    .nt-work .nt-heading{display:flex}
    .nt-work .nt-heading button{padding-left:8px;font-weight:600}
    .nt-work .nt-heading button+button{flex:0 0 32px}
    .nt-work .nt-blank{display:flex;flex-direction:column;gap:12px;align-items:start;margin:auto;max-width:360px;padding:20px}
    .nt-work .nt-view{flex:1;display:flex;flex-direction:column;min-height:0;min-width:0}
    .nt-work .nt-view>:not(iframe){padding:10px 16px}
    .nt-work .nt-frame{border:0;width:100%;flex:1;min-height:0}
    .nt-work .nt-history{flex:1;min-height:0;overflow:auto;overflow-anchor:none}
    .nt-work .nt-history article{max-width:740px;margin:16px auto;overflow-wrap:anywhere}
    .nt-work .nt-history article p{white-space:pre-wrap;line-height:1.65;margin:6px 0 20px}
    @container (max-width:660px){
      .nt-work .nt-tree{flex-basis:100%}
      .nt-work .nt-tree+.nt-view,.nt-work .nt-tree+.nt-blank{display:none}
    }
  `}}})
})
