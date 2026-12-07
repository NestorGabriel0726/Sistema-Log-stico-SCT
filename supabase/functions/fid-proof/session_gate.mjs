// F4 preflight: no listener, network, credentials, database or provider.
// Caller must provision a trusted issuer/key set outside request handling.
// Only ES256 is admitted until additional signing modes are explicitly tested.
const denied = () => new Error('FID_GATEWAY_DENIED');
const uuid = v => typeof v === 'string' &&
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(v);
const kidOk = v => typeof v === 'string' && /^[A-Za-z0-9._-]{1,128}$/.test(v);
const utf8 = new TextEncoder();
const decoder = new TextDecoder('utf-8', {fatal:true});
function decode(s) {
  if(typeof s !== 'string' || !/^[A-Za-z0-9_-]+$/.test(s) || s.length % 4 === 1) throw denied();
  const raw = atob(s.replaceAll('-', '+').replaceAll('_', '/'));
  const bytes = Uint8Array.from(raw, c => c.charCodeAt(0));
  if(btoa(raw).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'') !== s) throw denied();
  return bytes;
}
function object(segment) {
  const o = JSON.parse(decoder.decode(decode(segment)));
  if(!o || typeof o !== 'object' || Array.isArray(o)) throw denied();
  return o;
}
export async function createSessionGate({issuer, jwks, checkLiveSession, now = () => Date.now()}) {
  if(typeof issuer !== 'string' || !issuer.endsWith('/auth/v1') ||
    typeof checkLiveSession !== 'function' || typeof now !== 'function' ||
    !Array.isArray(jwks) || jwks.length < 1 || jwks.length > 16) throw denied();
  const url = new URL(issuer);
  if(url.protocol !== 'https:' || url.username || url.password || url.search || url.hash ||
    url.href !== issuer) throw denied();
  const keys = new Map();
  for(const j of jwks) {
    if(!j || !kidOk(j.kid) || keys.has(j.kid) || j.kty !== 'EC' ||
      j.crv !== 'P-256' || j.alg !== 'ES256' || ('d' in j) ||
      (j.use !== undefined && j.use !== 'sig') ||
      decode(j.x).length !== 32 || decode(j.y).length !== 32) throw denied();
    const key = await crypto.subtle.importKey('jwk',
      {kty:'EC',crv:'P-256',x:j.x,y:j.y,ext:true},
      {name:'ECDSA',namedCurve:'P-256'},false,['verify']);
    keys.set(j.kid,key);
  }
  return Object.freeze({
    async authenticate(authorization) {
      try {
        if(typeof authorization !== 'string' || authorization.length > 8192 ||
          !/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(authorization)) throw denied();
        const [a,b,c] = authorization.slice(7).split('.');
        const header = object(a);
        if(Object.keys(header).some(k => !['alg','kid','typ'].includes(k)) ||
          header.alg !== 'ES256' || !kidOk(header.kid) ||
          (header.typ !== undefined && header.typ !== 'JWT') || !keys.has(header.kid)) throw denied();
        const signature = decode(c);
        if(signature.length !== 64 || !await crypto.subtle.verify(
          {name:'ECDSA',hash:'SHA-256'},keys.get(header.kid),signature,utf8.encode(a+'.'+b))) throw denied();
        const p = object(b);
        const t = Math.floor(now()/1000);
        if(!Number.isSafeInteger(t) || p.iss !== issuer || p.aud !== 'authenticated' ||
          p.role !== 'authenticated' || !uuid(p.sub) || !uuid(p.session_id) ||
          !Number.isSafeInteger(p.exp) || p.exp <= t ||
          !Number.isSafeInteger(p.iat) || p.iat > t || p.exp <= p.iat ||
          (p.nbf !== undefined && (!Number.isSafeInteger(p.nbf) || p.nbf > t)) ||
          p.is_anonymous === true) throw denied();
        const identity = Object.freeze({userId:p.sub,sessionId:p.session_id});
        // This adapter must independently check auth.sessions and ownership.
        // A verified JWT alone is insufficient after logout/revocation.
        if(await checkLiveSession(identity) !== true ||
          !Number.isSafeInteger(Math.floor(now()/1000)) || p.exp <= Math.floor(now()/1000)) throw denied();
        return identity;
      } catch { throw denied(); }
    }
  });
}
