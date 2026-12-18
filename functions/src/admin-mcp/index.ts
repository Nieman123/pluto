// The Pluto admin connector for Claude, served at https://pluto.events/mcp
// (staging: the staging site). See docs/admin-mcp.md.
import express, { type Request, type Response } from 'express';
import { getApps, initializeApp } from 'firebase-admin/app';
import { getFirestore, type Firestore } from 'firebase-admin/firestore';
import { onRequest } from 'firebase-functions/v2/https';
import { StreamableHTTPServerTransport } from '@modelcontextprotocol/sdk/server/streamableHttp.js';
import { configureTrustedProxy } from '../ticketing/client-identity';
import { authenticate, bearerChallenge, oauthRouter } from './oauth';
import { HttpError, rateLimit } from './security';
import { createServer } from './tools';

export function createAdminMcpApp(db: Firestore) {
  const app = express();
  configureTrustedProxy(app);
  app.disable('x-powered-by');
  app.use((_req, res, next) => { res.set({ 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer' }); next(); });
  app.use(oauthRouter(db));

  app.post('/mcp', express.json({ limit: '1mb' }), async (req: Request, res: Response) => {
    res.set('Cache-Control', 'no-store');
    try {
      const actor = await authenticate(db, req.get('authorization'));
      if (!actor) {
        bearerChallenge(res, req.get('authorization') ? 'invalid_token' : undefined);
        return res.status(401).json({ error: 'invalid_token', error_description: 'Sign in to the Pluto admin connector.' });
      }
      await rateLimit(db, actor.uid, 'mcp', 600, 3600_000);
      const server = createServer(db, actor, req.ip || 'unknown');
      const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
      res.on('close', () => { transport.close().catch(() => undefined); server.close().catch(() => undefined); });
      await server.connect(transport);
      await transport.handleRequest(req, res, req.body);
    } catch (error) {
      if (error instanceof HttpError) return res.status(error.status).json({ error: error.code, error_description: error.message });
      console.error('admin-mcp request failed', error);
      if (!res.headersSent) res.status(500).json({ jsonrpc: '2.0', error: { code: -32603, message: 'Internal error' }, id: null });
    }
  });
  // Stateless server: no event stream to resume and no sessions to end.
  app.all('/mcp', (_req, res) => res.set('Allow', 'POST').status(405).json({ jsonrpc: '2.0', error: { code: -32000, message: 'Method not allowed.' }, id: null }));
  app.use((_req, res) => res.status(404).json({ error: 'not_found' }));
  return app;
}

let app: express.Express | undefined;
export const adminMcp = onRequest(
  { region: 'us-central1', memory: '256MiB', cpu: 1, minInstances: 0, maxInstances: 3, concurrency: 8, timeoutSeconds: 60 },
  (req, res) => {
    if (!getApps().some(a => a.name === '[DEFAULT]')) initializeApp();
    app ??= createAdminMcpApp(getFirestore());
    return app(req, res);
  },
);
