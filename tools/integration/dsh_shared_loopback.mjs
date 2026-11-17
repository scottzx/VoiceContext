// Fixed loopback entry for the desktop profile's own web server.
// Tailscale Serve proxies the phone and the browser to this port. Requests are
// dispatched through the desktop process, so they share its session writer
// instead of starting a second `dsh web`.
import { createServer } from 'node:http';

export const name = 'yima-shared-loopback';
export const inject = ['connection', 'webServer'];

export function apply(ctx, config) {
  const host = config.host ?? '127.0.0.1';
  const port = config.port;
  if (host !== '127.0.0.1' && host !== '::1') {
    throw new Error('yima-shared-loopback: host must be a loopback address');
  }
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error('yima-shared-loopback: a valid port is required');
  }
  const connection = ctx.connection;
  const carrier = ctx.webServer;
  const upstream = carrier?.server;
  if (carrier?.protocol !== 'http:' || typeof upstream?.emit !== 'function' ||
      !Array.isArray(connection?.trustedHosts)) {
    throw new Error('yima-shared-loopback: installed DSH carrier API has changed');
  }

  return ctx.effect(async () => {
    const authority = `${host}:${port}`;
    const sockets = new Set();
    const server = createServer((req, res) => {
      upstream.emit('request', req, res);
    });
    server.on('connection', (socket) => {
      sockets.add(socket);
      socket.once('close', () => sockets.delete(socket));
    });
    server.on('upgrade', (req, socket, head) => {
      upstream.emit('upgrade', req, socket, head);
    });

    await new Promise((resolve, reject) => {
      const onError = (error) => reject(error);
      server.once('error', onError);
      server.listen(port, host, () => {
        server.off('error', onError);
        resolve();
      });
    });
    server.on('error', (error) => ctx.logger?.warn?.(error));
    const added = !connection.trustedHosts.includes(authority);
    if (added) connection.trustedHosts.push(authority);
    console.log(`dsh web shared: http://${authority}/ (same backend as the desktop app)`);

    return async () => {
      if (added) {
        const index = connection.trustedHosts.indexOf(authority);
        if (index !== -1) connection.trustedHosts.splice(index, 1);
      }
      await new Promise((resolve) => {
        server.close(resolve);
        for (const socket of sockets) socket.destroy();
      });
    };
  }, 'yima-shared-loopback: fixed loopback entry');
}
