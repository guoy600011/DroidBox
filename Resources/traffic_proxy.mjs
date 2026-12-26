#!/usr/bin/env node
/**
 * DroidBox 零依赖本地 HTTP/HTTPS 小白流量诊断与抓包引擎
 * - 使用 Node.js 原生内置模块 + macOS /usr/bin/openssl，无需任何 npm 包
 * - 自动签发本地根 CA 与按域名动态证书，解密明文 HTTP/HTTPS 请求与响应
 * - 遇到启用了强 SSL Pinning（证书绑定）的域名，自动降级为透明直连透传，绝不导致 App 断网！
 * - 自动过滤静态图片/音视频噪音，并对疑似风控、限流、价格/优惠券、设备指纹信号打中文标签
 */
import http from 'node:http';
import https from 'node:https';
import net from 'node:net';
import tls from 'node:tls';
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { execFileSync } from 'node:child_process';

const PORT = parseInt(process.argv[2] || '18888', 10);
const CERT_DIR = process.argv[3] || path.join(process.env.HOME || '/tmp', 'Library/Application Support/DroidBox/certs');
fs.mkdirSync(CERT_DIR, { recursive: true });

const CA_KEY = path.join(CERT_DIR, 'droidbox_ca.key');
const CA_CRT = path.join(CERT_DIR, 'droidbox_ca.crt');
const CA_SRL = path.join(CERT_DIR, 'droidbox_ca.srl');

function ensureRootCA() {
  let needRegen = !fs.existsSync(CA_KEY) || !fs.existsSync(CA_CRT);
  if (!needRegen) {
    // 校验旧证书是否具备合法 X.509 v3 CA:TRUE 扩展（修复早期 LibreSSL 无扩展 v1 证书）
    try {
      const txt = execFileSync('/usr/bin/openssl', ['x509', '-in', CA_CRT, '-noout', '-text']).toString();
      if (!txt.includes('CA:TRUE')) needRegen = true;
    } catch {
      needRegen = true;
    }
  }
  if (needRegen) {
    // 清理旧的缓存域名证书与旧 CA
    for (const f of fs.readdirSync(CERT_DIR)) {
      try { fs.unlinkSync(path.join(CERT_DIR, f)); } catch {}
    }
    const caConf = path.join(CERT_DIR, 'ca.cnf');
    fs.writeFileSync(caConf, [
      '[req]',
      'distinguished_name = dn',
      'x509_extensions = v3_ca',
      'prompt = no',
      '[dn]',
      'C = CN',
      'O = DroidBox',
      'CN = DroidBox Local Diagnostic CA',
      '[v3_ca]',
      'basicConstraints = critical,CA:TRUE',
      'keyUsage = critical,digitalSignature,keyCertSign,cRLSign',
      'subjectKeyIdentifier = hash',
      'authorityKeyIdentifier = keyid:always,issuer'
    ].join('\n') + '\n');

    execFileSync('/usr/bin/openssl', [
      'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
      '-keyout', CA_KEY, '-out', CA_CRT,
      '-days', '3650', '-sha256',
      '-config', caConf
    ], { stdio: 'ignore' });
    try { fs.unlinkSync(caConf); } catch {}
  }
  const hash = execFileSync('/usr/bin/openssl', [
    'x509', '-inform', 'PEM', '-subject_hash_old', '-in', CA_CRT, '-noout'
  ]).toString().trim();
  const androidCertFile = path.join(CERT_DIR, `${hash}.0`);
  if (!fs.existsSync(androidCertFile)) {
    const pem = fs.readFileSync(CA_CRT, 'utf8');
    const txt = execFileSync('/usr/bin/openssl', ['x509', '-inform', 'PEM', '-text', '-in', CA_CRT, '-noout']).toString();
    fs.writeFileSync(androidCertFile, pem + '\n' + txt, 'utf8');
  }
  return { hash, androidCertFile };
}

const caInfo = ensureRootCA();
const hostCertCache = new Map();
const passthroughHosts = new Set(); // 自动记住启用了严格 SSL Pinning 的域名，下次直接透传不报错
let seqId = 1;

function emitEvent(obj) {
  process.stdout.write(JSON.stringify(obj) + '\n');
}

function getOrCreateHostCert(hostname) {
  const safeHost = hostname.replace(/[^a-zA-Z0-9.-]/g, '');
  if (hostCertCache.has(safeHost)) return hostCertCache.get(safeHost);

  const keyPath = path.join(CERT_DIR, `h_${safeHost}.key`);
  const csrPath = path.join(CERT_DIR, `h_${safeHost}.csr`);
  const crtPath = path.join(CERT_DIR, `h_${safeHost}.crt`);
  const extPath = path.join(CERT_DIR, `h_${safeHost}.ext`);

  if (!fs.existsSync(keyPath) || !fs.existsSync(crtPath)) {
    const isIP = /^\d+\.\d+\.\d+\.\d+$/.test(safeHost);
    const san = isIP ? `IP:${safeHost}` : `DNS:${safeHost},DNS:*.${safeHost}`;
    fs.writeFileSync(extPath, `basicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\nsubjectAltName=${san}\n`);
    execFileSync('/usr/bin/openssl', [
      'req', '-newkey', 'rsa:2048', '-nodes',
      '-keyout', keyPath, '-out', csrPath,
      '-subj', `/CN=${safeHost}`
    ], { stdio: 'ignore' });
    execFileSync('/usr/bin/openssl', [
      'x509', '-req', '-in', csrPath,
      '-CA', CA_CRT, '-CAkey', CA_KEY, '-CAcreateserial', '-CAserial', CA_SRL,
      '-out', crtPath, '-days', '365', '-sha256', '-extfile', extPath
    ], { stdio: 'ignore' });
    for (const f of [csrPath, extPath]) {
      try { fs.unlinkSync(f); } catch {}
    }
  }
  const pair = { key: fs.readFileSync(keyPath), cert: fs.readFileSync(crtPath) };
  hostCertCache.set(safeHost, pair);
  return pair;
}

const RISK_REGEX = /(\brisk\b|fengkong|风控|\bblocked?\b|\bdenied\b|ratelimit|rate_limit|频控|captcha|验证码|abnormal|异常|\bforbid(den)?\b|拦截|受限|火爆|\banti[-_]?(bot|fraud|cheat|spam))/i;
const AD_SDK_REGEX = /(bayescom\.com|gepush\.com|getui\.(net|com)|umeng\.com|doubleclick\.net|pangolin-sdk|snssdk\.com\/ad|ad\.qq\.com)/i;
const PRICE_REGEX = /(price|fare|coupon|discount|立减|低价|cabin|flight|ticket|order|member|vip|promo|subsidy|补贴|特惠)/i;
const DEVICE_REGEX = /(deviceid|device_id|android_id|oaid|imei|fingerprint|emulator|magisk|xposed|\broot\b|\bgid\b|\buid\b|\btoken\b)/i;
const STATIC_EXT_REGEX = /\.(png|jpe?g|webp|gif|svg|ico|woff2?|ttf|mp4|m3u8|ts|mp3|css)(\?|$)/i;

function classifyTraffic(host, reqPath, statusCode, contentType, reqText, respText) {
  const ct = (contentType || '').toLowerCase();
  const isMedia = STATIC_EXT_REGEX.test(reqPath) || ct.startsWith('image/') || ct.startsWith('video/') || ct.startsWith('audio/') || ct.startsWith('font/');
  const isAdSDK = AD_SDK_REGEX.test(host);

  const combined = `${host}${reqPath}\n${reqText}\n${respText}`;
  const tags = [];
  const matched = new Set();

  if (isAdSDK) {
    tags.push('广告/推送SDK');
  } else {
    if (statusCode === 403 || statusCode === 429 || statusCode === 418 || statusCode === 451) {
      tags.push('风控/限流');
      matched.add(`HTTP ${statusCode}`);
    }
    const rMatch = combined.match(RISK_REGEX);
    if (rMatch) {
      if (!tags.includes('风控/限流')) tags.push('风控/限流');
      matched.add(rMatch[0]);
    }
    const pMatch = combined.match(PRICE_REGEX);
    if (pMatch) {
      tags.push('价格/优惠');
      matched.add(pMatch[0]);
    }
    const dMatch = combined.match(DEVICE_REGEX);
    if (dMatch) {
      tags.push('设备/账号指纹');
      matched.add(dMatch[0]);
    }
  }

  let summary = '';
  if (isAdSDK) {
    summary = `第三方广告/推送 SDK 请求 (${statusCode})`;
  } else if (tags.includes('风控/限流')) {
    summary = `命中疑似风控/拦截信号 (${Array.from(matched).slice(0, 3).join(', ')})`;
  } else if (tags.includes('价格/优惠')) {
    summary = `疑似价格/订单/优惠业务接口 (${Array.from(matched).slice(0, 3).join(', ')})`;
  } else if (tags.includes('设备/账号指纹')) {
    summary = `包含设备标识或账号凭证上报`;
  } else if (isMedia) {
    summary = '静态图片/媒体资源';
  } else {
    summary = `普通业务请求 (${statusCode})`;
  }

  return {
    category: isMedia ? 'media' : 'business',
    tags,
    matchedKeywords: Array.from(matched).slice(0, 6),
    summary
  };
}

function decompressBody(buf, encoding) {
  if (!buf || buf.length === 0) return '';
  try {
    const enc = (encoding || '').toLowerCase();
    let out = buf;
    if (enc.includes('gzip')) out = zlib.gunzipSync(buf);
    else if (enc.includes('deflate')) out = zlib.inflateSync(buf);
    else if (enc.includes('br')) out = zlib.brotliDecompressSync(buf);
    const text = out.toString('utf8');
    // 判断是否为可读文本（排除二进制 protobuf/图片乱码）
    let printable = 0;
    const sampleLen = Math.min(text.length, 300);
    for (let i = 0; i < sampleLen; i++) {
      const code = text.charCodeAt(i);
      if (code >= 32 || code === 9 || code === 10 || code === 13 || code > 127) printable++;
    }
    if (sampleLen > 20 && printable / sampleLen < 0.78) {
      return `[二进制或应用层加密报文，长度 ${buf.length} 字节]`;
    }
    return text.slice(0, 2400);
  } catch {
    return `[压缩或加密响应，长度 ${buf.length} 字节]`;
  }
}

function forwardHTTPRequest(clientReq, clientRes, isTLS, targetHost, targetPort) {
  const start = Date.now();
  const reqChunks = [];
  let reqBytes = 0;
  clientReq.on('data', chunk => {
    reqBytes += chunk.length;
    if (reqBytes < 32768) reqChunks.push(chunk);
  });

  clientReq.on('end', () => {
    const reqBodyBuf = Buffer.concat(reqChunks);
    const reqPath = clientReq.url || '/';
    let parsedPath = reqPath;
    let host = targetHost || (clientReq.headers.host || '').split(':')[0];
    let port = targetPort || (isTLS ? 443 : 80);

    if (!isTLS && reqPath.startsWith('http://')) {
      try {
        const u = new URL(reqPath);
        host = u.hostname;
        port = u.port ? parseInt(u.port, 10) : 80;
        parsedPath = u.pathname + u.search;
      } catch {}
    }

    const outHeaders = { ...clientReq.headers };
    delete outHeaders['proxy-connection'];

    const transport = isTLS ? https : http;
    const upReq = transport.request({
      hostname: host,
      port,
      path: parsedPath,
      method: clientReq.method,
      headers: outHeaders,
      rejectUnauthorized: false,
      timeout: 15000
    }, upRes => {
      const resChunks = [];
      let resBytes = 0;
      const contentType = upRes.headers['content-type'] || '';
      const shouldCapture = !STATIC_EXT_REGEX.test(parsedPath) && !contentType.startsWith('image/') && !contentType.startsWith('video/');

      clientRes.writeHead(upRes.statusCode || 200, upRes.headers);
      upRes.on('data', chunk => {
        clientRes.write(chunk);
        resBytes += chunk.length;
        if (shouldCapture && resBytes < 65536) resChunks.push(chunk);
      });
      upRes.on('end', () => {
        clientRes.end();
        const durationMs = Date.now() - start;
        const reqText = reqBodyBuf.length > 0 ? decompressBody(reqBodyBuf, clientReq.headers['content-encoding']) : '';
        const respText = shouldCapture ? decompressBody(Buffer.concat(resChunks), upRes.headers['content-encoding']) : '';
        const info = classifyTraffic(host, parsedPath, upRes.statusCode || 0, contentType, reqText, respText);

        emitEvent({
          type: 'entry',
          id: seqId++,
          timestamp: new Date().toISOString(),
          scheme: isTLS ? 'HTTPS' : 'HTTP',
          method: clientReq.method || 'GET',
          host,
          path: parsedPath.slice(0, 300),
          statusCode: upRes.statusCode || 0,
          durationMs,
          responseBytes: resBytes,
          contentType: contentType.split(';')[0],
          category: info.category,
          tags: info.tags,
          matchedKeywords: info.matchedKeywords,
          summary: info.summary,
          requestPreview: reqText.slice(0, 600),
          responsePreview: respText.slice(0, 1600)
        });
      });
    });

    upReq.on('error', err => {
      if (!clientRes.headersSent) {
        clientRes.writeHead(502);
      }
      clientRes.end('Bad Gateway');
      emitEvent({
        type: 'entry',
        id: seqId++,
        timestamp: new Date().toISOString(),
        scheme: isTLS ? 'HTTPS' : 'HTTP',
        method: clientReq.method || 'GET',
        host,
        path: parsedPath.slice(0, 300),
        statusCode: 502,
        durationMs: Date.now() - start,
        responseBytes: 0,
        contentType: '',
        category: 'business',
        tags: ['连接失败'],
        matchedKeywords: [err.code || 'ERR'],
        summary: `上游连接异常：${err.message}`,
        requestPreview: '',
        responsePreview: ''
      });
    });

    if (reqBodyBuf.length > 0) upReq.write(reqBodyBuf);
    upReq.end();
  });
}

function tunnelPassthrough(clientSocket, head, host, port, reason) {
  const start = Date.now();
  const serverSocket = net.connect(port, host, () => {
    clientSocket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
    if (head && head.length) serverSocket.write(head);
    serverSocket.pipe(clientSocket);
    clientSocket.pipe(serverSocket);
  });
  serverSocket.on('error', () => { try { clientSocket.destroy(); } catch {} });
  clientSocket.on('error', () => { try { serverSocket.destroy(); } catch {} });

  emitEvent({
    type: 'entry',
    id: seqId++,
    timestamp: new Date().toISOString(),
    scheme: 'TLS直连',
    method: 'CONNECT',
    host,
    path: `:${port}`,
    statusCode: 200,
    durationMs: Date.now() - start,
    responseBytes: 0,
    contentType: 'encrypted',
    category: 'pinning',
    tags: ['强证书校验(已直连)'],
    matchedKeywords: ['SSL Pinning'],
    summary: reason || 'App 启用了强证书绑定，已自动切换安全直连保证正常使用',
    requestPreview: '',
    responsePreview: '此域名由 App 开启了 SSL Pinning（证书绑定），DroidBox 已自动透传防止断网，仅记录连接域名。'
  });
}

const server = http.createServer((req, res) => {
  forwardHTTPRequest(req, res, false, null, null);
});

server.on('connect', (req, clientSocket, head) => {
  const [host, portStr] = (req.url || '').split(':');
  const port = parseInt(portStr || '443', 10);
  if (!host) {
    clientSocket.destroy();
    return;
  }

  // 若该域名之前触发过 SSL Pinning 拒绝代理证书，自动走透明直连，绝不卡死 App！
  if (passthroughHosts.has(host) || port !== 443) {
    tunnelPassthrough(clientSocket, head, host, port, '已记忆强加密域名，自动直连透传');
    return;
  }

  let certPair;
  try {
    certPair = getOrCreateHostCert(host);
  } catch {
    tunnelPassthrough(clientSocket, head, host, port, '证书签发跳过，自动直连');
    return;
  }

  clientSocket.write('HTTP/1.1 200 Connection Established\r\n\r\n');

  const tlsSocket = new tls.TLSSocket(clientSocket, {
    isServer: true,
    key: certPair.key,
    cert: certPair.cert
  });

  let handshakeComplete = false;
  tlsSocket.once('secure', () => {
    handshakeComplete = true;
  });

  tlsSocket.on('error', err => {
    // 仅在 TLS 握手尚未完成前被客户端拒绝证书才判定为 SSL Pinning；
    // 握手已成功后出现的 ECONNRESET 只是 App 取消请求或关闭空闲长连接，绝不能误判为强证书校验！
    if (!handshakeComplete && err && (err.code === 'ECONNRESET' || /certificate|alert|handshake|unknown ca/i.test(err.message || ''))) {
      passthroughHosts.add(host);
      emitEvent({
        type: 'entry',
        id: seqId++,
        timestamp: new Date().toISOString(),
        scheme: 'TLS校验',
        method: 'CONNECT',
        host,
        path: ':443',
        statusCode: 0,
        durationMs: 0,
        responseBytes: 0,
        contentType: 'encrypted',
        category: 'pinning',
        tags: ['强证书校验(自动透传)'],
        matchedKeywords: ['SSL Pinning'],
        summary: `检测到 ${host} 握手拒绝证书，下次自动直连透传防断网`,
        requestPreview: '',
        responsePreview: `TLS 握手阶段提示：${err.message}`
      });
    }
    try { clientSocket.destroy(); } catch {}
  });

  // 将解密后的 TLS 流交给轻量虚拟 HTTP 服务器解析
  const innerServer = http.createServer((innerReq, innerRes) => {
    forwardHTTPRequest(innerReq, innerRes, true, host, port);
  });
  innerServer.emit('connection', tlsSocket);
  if (head && head.length) tlsSocket.unshift(head);
});

server.listen(PORT, '127.0.0.1', () => {
  emitEvent({
    type: 'ready',
    port: PORT,
    caHash: caInfo.hash,
    androidCertFile: caInfo.androidCertFile
  });
});

process.on('SIGTERM', () => { server.close(); process.exit(0); });
process.on('SIGINT', () => { server.close(); process.exit(0); });
