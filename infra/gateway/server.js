// Token gateway: agents hold only a per-run session token; the real subscription
// token lives here. Enforces TTL, request budget, path and model allowlists. No bodies are logged.
import http from 'node:http';
import https from 'node:https';
import crypto from 'node:crypto';

const UPSTREAM = new URL(process.env.UPSTREAM_URL || 'https://api.anthropic.com');
const REAL_TOKEN = process.env.UPSTREAM_TOKEN;
if (!REAL_TOKEN) { console.error('UPSTREAM_TOKEN missing'); process.exit(1); }
const ALLOWED_PATHS = [/^\/v1\/messages(\/count_tokens)?(\?.*)?$/];
const MAX_BODY = 32 * 1024 * 1024;
const sessions = new Map(); // token -> {role, exp, maxRequests, used, models}

const log = (o) => console.log(JSON.stringify({ t: new Date().toISOString(), ...o }));
const send = (res, code, obj) => { res.writeHead(code, { 'content-type': 'application/json' }); res.end(JSON.stringify(obj)); };

function sessionFrom(req) {
  const auth = req.headers['authorization'] || '';
  const tok = auth.startsWith('Bearer ') ? auth.slice(7) : req.headers['x-api-key'];
  const s = tok && sessions.get(tok);
  if (!s) return null;
  if (Date.now() > s.exp) { sessions.delete(tok); return null; }
  return s;
}

const gw = http.createServer((req, res) => {
  const s = sessionFrom(req);
  if (!s) { log({ ev: 'deny', why: 'bad_or_expired_token', path: req.url }); return send(res, 401, { error: 'unauthorized' }); }
  if (!ALLOWED_PATHS.some((re) => re.test(req.url))) { log({ ev: 'deny', role: s.role, why: 'path', path: req.url }); return send(res, 404, { error: 'path_not_allowed' }); }
  if (s.used >= s.maxRequests) { log({ ev: 'deny', role: s.role, why: 'budget' }); return send(res, 429, { error: 'request_budget_exhausted' }); }
  const chunks = []; let size = 0;
  req.on('data', (c) => { size += c.length; if (size > MAX_BODY) { req.destroy(); } else chunks.push(c); });
  req.on('end', () => {
    const body = Buffer.concat(chunks);
    if (s.models) {
      let model; try { model = JSON.parse(body.toString()).model; } catch {}
      if (!s.models.includes(model)) { log({ ev: 'deny', role: s.role, why: 'model', model }); return send(res, 403, { error: 'model_not_allowed', model }); }
    }
    s.used++;
    const headers = { ...req.headers };
    for (const h of ['authorization', 'x-api-key', 'host', 'content-length', 'connection']) delete headers[h];
    headers['authorization'] = `Bearer ${REAL_TOKEN}`;
    headers['host'] = UPSTREAM.host;
    headers['content-length'] = body.length;
    const lib = UPSTREAM.protocol === 'https:' ? https : http;
    const up = lib.request({ hostname: UPSTREAM.hostname, port: UPSTREAM.port || undefined, path: req.url, method: req.method, headers }, (ur) => {
      log({ ev: 'fwd', role: s.role, path: req.url, status: ur.statusCode, n: s.used });
      res.writeHead(ur.statusCode, ur.headers); ur.pipe(res);
    });
    up.on('error', (e) => { log({ ev: 'upstream_error', msg: e.message }); if (!res.headersSent) send(res, 502, { error: 'upstream_error' }); else res.destroy(); });
    up.end(body);
  });
});
gw.listen(8080, '0.0.0.0');

// Admin API: loopback only, used through `docker exec` by the controller.
http.createServer((req, res) => {
  let b = ''; req.on('data', (c) => (b += c));
  req.on('end', () => {
    const j = b ? JSON.parse(b) : {};
    if (req.url === '/issue') {
      const token = 'sk-ant-oat01-fsess-' + crypto.randomBytes(24).toString('hex');
      sessions.set(token, { role: j.role || 'unknown', exp: Date.now() + (j.ttl_s || 3600) * 1000, maxRequests: j.max_requests || 100, used: 0, models: j.models || null });
      log({ ev: 'issue', role: j.role, ttl_s: j.ttl_s, max: j.max_requests, models: j.models });
      return send(res, 200, { token });
    }
    if (req.url === '/revoke') { const ok = sessions.delete(j.token); log({ ev: 'revoke', ok }); return send(res, 200, { ok }); }
    if (req.url === '/sessions') return send(res, 200, [...sessions.values()].map(({ role, exp, used, maxRequests }) => ({ role, exp, used, maxRequests })));
    send(res, 404, {});
  });
}).listen(9000, '127.0.0.1');
log({ ev: 'start', upstream: UPSTREAM.origin });
