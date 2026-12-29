// Shared public metadata for the SDK, saved devices and clipboard invitations.
// Never spread an identity profile or a raw rule into a public descriptor.
import {isIPv6} from 'node:net'

const v1='nekotunnel://pair?v=1#',v2='nekotunnel://pair?v=2#'
const basic=['peer','name','server','relay','key','hostKey','wss','api']
const extra=['protocol','ip_family','relay_mode','relay_protocol','relay_rules']
export const qrLimit=2048
function valid(ok){if(!ok)throw Error('Invalid device settings')}
function endpoint(value,port){
  valid(typeof value==='string'&&value.length<=300)
  value=value.trim()
  if(isIPv6(value))value='['+value+']'
  const parts=/^([a-zA-Z0-9.-]+|\[[\da-fA-F:.]+\])(?::(\d{1,5}))?$/.exec(value)
  valid(parts&&(!parts[1].startsWith('[')||isIPv6(parts[1].slice(1,-1))))
  port=Number(parts[2]??port)
  valid(port>0&&port<=65535)
  return parts[1]+':'+port
}
export function publicKey(k){
  valid(typeof k==='string'&&k.length===44&&Buffer.from(k,'base64').length===32&&Buffer.from(k,'base64').toString('base64')===k)
  return k
}
function address(url,scheme,root=false){
  valid(typeof url==='string'&&Buffer.byteLength(url)<=512&&!/[\s@\\?#\x00-\x1F\x7F]/.test(url))
  valid(url.startsWith(scheme+'://')&&!url.startsWith(scheme+':///'))
  const parsed=new URL(url)
  valid(parsed.port!=='0'&&parsed.hostname&&parsed.protocol===scheme+':')
  if(root)valid(parsed.pathname==='/'&&!url.slice(6).replace(/\/+$/,'').includes('/'))
}
function relayRules(rules){
  valid(Array.isArray(rules)&&rules.length<=64)
  const seen=new Set()
  return rules.map(rule=>{
    valid(rule&&Object.keys(rule).every(k=>['relay','protocol','url'].includes(k)))
    const relay=endpoint(rule.relay,21117).toLowerCase()
    const match=relay.startsWith('[')?new URL('http://'+relay).hostname+relay.slice(relay.lastIndexOf(':')):relay
    const {protocol,url=''}=rule
    valid(['tcp','ws','wss'].includes(protocol)&&typeof url==='string')
    valid(!seen.has(match))
    seen.add(match)
    if(url){
      valid(protocol!=='tcp')
      address(url,protocol)
    }else if(protocol==='ws')valid(Number(relay.slice(relay.lastIndexOf(':')+1))<=65533)
    return {relay,protocol,...(url?{url}:{})}
  })
}

export function serverConfig(d){
  const host=endpoint(d.host??d.server,21116)
  const pos=host.lastIndexOf(':')
  const mode=d.relay_mode||((d.relay??'').trim()?'':'auto')
  valid(['auto','fixed',''].includes(mode))
  const fixed=mode!=='auto'
  const relay=fixed?endpoint(d.relay,21117):endpoint(host.slice(0,pos),Number(host.slice(pos+1))+1)
  const key=publicKey(d.key),api=d.api??d.api_server??'',wss=d.wss??''
  valid(typeof api==='string'&&typeof wss==='string')
  if(api)address(api,api.startsWith('https:')?'https':'http')
  if(wss)address(wss,'wss',true)
  const protocol=d.protocol||'auto',ip_family=d.ip_family||'auto',relay_protocol=d.relay_protocol||'auto'
  valid(['auto','ipv4','ipv6'].includes(ip_family))
  valid(['auto','tcp','quic','kcp','webrtc','wss'].includes(protocol)&&(protocol!=='wss'||!!wss))
  valid(['auto','tcp','ws','wss'].includes(relay_protocol))
  const rules=relayRules(d.relay_rules??[])
  return {host,relay,key,api,wss,...(mode?{relay_mode:mode}:{}),
    ...(protocol!=='auto'?{protocol}:{}),...(ip_family!=='auto'?{ip_family}:{}),
    ...(relay_protocol!=='auto'?{relay_protocol}:{}),...(rules.length?{relay_rules:rules}:{})}
}
export function descriptor(d){
  valid(d&&typeof d.peer==='string'&&/^[\w-]{6,64}$/.test(d.peer))
  const {host,...network}=serverConfig(d)
  const hostKey=d.hostKey?publicKey(d.hostKey):''
  const name=(typeof d.name==='string'?d.name.trim():'').slice(0,100)||d.peer
  return {peer:d.peer,name,hostKey,server:host,...network}
}
export function invitation(d){
  const value=descriptor(d)
  publicKey(value.hostKey)
  // Old clients infer a fallback for an empty relay. A fixed pin and any
  // transport override need v2, so old clients cannot silently discard them.
  if(value.relay_mode==='auto'){
    value.relay=''
    if(!value.protocol&&!value.ip_family&&!value.relay_rules&&!value.relay_protocol)delete value.relay_mode
  }
  const prefix=extra.some(k=>Object.hasOwn(value,k))?v2:v1
  const text=prefix+Buffer.from(JSON.stringify(value)).toString('base64url')
  valid(text.length<=16384)
  return text
}
export function parseInvite(text){
  valid(typeof text==='string'&&text.length<=16384)
  const prefix=text.startsWith(v2)?v2:v1
  valid(text.startsWith(prefix))
  const raw=text.slice(prefix.length)
  valid(/^[\w-]+$/.test(raw))
  const value=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(Buffer.from(raw,'base64url')))
  valid(Object.entries(value).every(([k,v])=>basic.includes(k)?typeof v==='string':
    prefix===v2&&extra.includes(k)&&(k==='relay_rules'?Array.isArray(v):typeof v==='string')))
  const d=descriptor(value)
  publicKey(d.hostKey)
  return d
}
