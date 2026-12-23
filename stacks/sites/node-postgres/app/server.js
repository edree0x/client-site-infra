'use strict';

// Minimal app container for the node-postgres reference stack: a health
// endpoint, a database ping, and one real query. Small on purpose - the point
// of this repo is the infrastructure around it, not the app.

const http = require('http');
const { Pool } = require('pg');

const port = Number(process.env.PORT || 3000);
const pool = new Pool({
  connectionString: process.env.DATABASE_URL,
  max: 5,
  connectionTimeoutMillis: 5000,
});

const server = http.createServer(async (req, res) => {
  const url = req.url.split('?')[0];

  if (url === '/healthz') {
    try {
      await pool.query('SELECT 1');
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ status: 'ok', db: 'ok' }));
    } catch (error) {
      res.writeHead(503, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ status: 'degraded', db: error.message }));
    }
    return;
  }

  if (url === '/') {
    try {
      const { rows } = await pool.query('SELECT now() AS now');
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
      res.end(
        '<!doctype html><title>' +
          (process.env.SITE_DOMAIN || 'site') +
          '</title><h1>It is up.</h1><p>Database time: ' +
          rows[0].now.toISOString() +
          '</p>'
      );
    } catch (error) {
      res.writeHead(500, { 'content-type': 'text/plain' });
      res.end('database error: ' + error.message);
    }
    return;
  }

  res.writeHead(404, { 'content-type': 'text/plain' });
  res.end('not found');
});

server.listen(port, '0.0.0.0', () => {
  console.log('listening on ' + port);
});

for (const signal of ['SIGTERM', 'SIGINT']) {
  process.on(signal, () => {
    server.close(() => pool.end().then(() => process.exit(0)));
  });
}
