import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { request as httpRequest } from 'node:http';
import { createServer, connect } from 'node:net';
import { apply } from './dsh_shared_loopback.mjs';

function freePort() {
  return new Promise((resolve, reject) => {
    const probe = createServer();
    probe.once('error', reject);
    probe.listen(0, '127.0.0.1', () => {
      const { port } = probe.address();
      probe.close(() => resolve(port));
    });
  });
}

const port = await freePort();
const upstream = new EventEmitter();
const seen = [];
upstream.on('request', (_req, res) => {
  seen.push('request');
  res.writeHead(204);
  res.end();
});
upstream.on('upgrade', (req, socket) => {
  seen.push(`upgrade ${req.url}`);
  socket.end('HTTP/1.1 101 Switching Protocols\r\n\r\n');
});
const trustedHosts = ['127.0.0.1:3080'];
const ctx = {
  webServer: { protocol: 'http:', server: upstream },
  connection: { trustedHosts },
  effect: (fn) => fn(),
};

const dispose = await apply(ctx, { host: '127.0.0.1', port });
assert.deepEqual(trustedHosts, ['127.0.0.1:3080', `127.0.0.1:${port}`]);

await new Promise((resolve, reject) => {
  const req = httpRequest({ host: '127.0.0.1', port, path: '/connect' }, (res) => {
    res.resume();
    assert.equal(res.statusCode, 204);
    resolve();
  });
  req.once('error', reject);
  req.end();
});

await new Promise((resolve, reject) => {
  const socket = connect(port, '127.0.0.1', () => {
    socket.write('GET /connect HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n');
  });
  socket.once('data', (chunk) => {
    assert.match(chunk.toString(), /^HTTP\/1\.1 101/);
    socket.end();
    resolve();
  });
  socket.once('error', reject);
});

assert.deepEqual(seen, ['request', 'upgrade /connect']);
await dispose();
assert.deepEqual(trustedHosts, ['127.0.0.1:3080']);

assert.throws(() => apply(ctx, { host: '192.168.1.2', port }));
assert.throws(() => apply(ctx, { host: '127.0.0.1', port: 0 }));
assert.throws(() => apply({
  webServer: { protocol: 'https:', server: upstream },
  connection: { trustedHosts },
  effect: (fn) => fn(),
}, { port }));

console.log('PASS: shared loopback forwards request and upgrade, then releases its trust grant');
