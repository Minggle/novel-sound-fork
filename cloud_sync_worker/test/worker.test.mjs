import test from 'node:test';
import assert from 'node:assert/strict';
import worker from '../src/index.ts';

class FakeD1Statement {
  constructor(db, sql, params = []) {
    this.db = db;
    this.sql = sql;
    this.params = params;
  }

  bind(...params) {
    return new FakeD1Statement(this.db, this.sql, params);
  }

  async first() {
    const res = await this.all();
    return res.results[0] ?? null;
  }

  async run() {
    this.db._exec(this.sql, this.params);
    return { success: true };
  }

  async all() {
    const results = this.db._query(this.sql, this.params);
    return { success: true, results };
  }
}

class FakeD1Database {
  constructor() {
    this.currentRevision = 0;
    this.records = new Map();
    this.devices = new Map();
  }

  prepare(sql) {
    return new FakeD1Statement(this, sql.trim());
  }

  async batch(statements) {
    const out = [];
    for (const stmt of statements) {
      out.push(await stmt.run());
    }
    return out;
  }

  _exec(sql, params) {
    if (sql.startsWith('INSERT OR IGNORE INTO sync_state')) {
      return;
    }
    if (sql.startsWith('UPDATE sync_state SET current_revision')) {
      this.currentRevision = params[0];
      return;
    }
    if (sql.startsWith('INSERT INTO sync_records')) {
      const [
        namespace,
        entity_key,
        payload,
        deleted,
        revision,
        client_time,
        server_time,
        device_id,
        device_name,
      ] = params;
      this.records.set(`${namespace}\0${entity_key}`, {
        namespace,
        entity_key,
        payload,
        deleted,
        revision,
        client_time,
        server_time,
        device_id,
        device_name,
      });
      return;
    }
    if (sql.startsWith('INSERT INTO sync_devices')) {
      const [device_id, device_name, platform, last_sync_at, last_revision] = params;
      this.devices.set(device_id, {
        device_id,
        device_name,
        platform,
        last_sync_at,
        last_revision,
      });
      return;
    }
    if (sql.startsWith('DELETE FROM sync_records')) {
      this.records.clear();
      return;
    }
    if (sql.startsWith('DELETE FROM sync_devices')) {
      this.devices.clear();
      return;
    }
    throw new Error(`Unsupported exec SQL in fake D1: ${sql}`);
  }

  _query(sql, params) {
    if (sql.startsWith('SELECT current_revision FROM sync_state')) {
      return [{ current_revision: this.currentRevision }];
    }
    if (sql.startsWith('SELECT namespace, COUNT(*)')) {
      const counts = new Map();
      for (const r of this.records.values()) {
        if (r.deleted === 0) {
          counts.set(r.namespace, (counts.get(r.namespace) ?? 0) + 1);
        }
      }
      return [...counts.entries()].map(([namespace, count]) => ({ namespace, count }));
    }
    if (sql.startsWith('SELECT device_id, device_name')) {
      return [...this.devices.values()].sort((a, b) => b.last_sync_at - a.last_sync_at);
    }
    if (sql.startsWith('SELECT payload, deleted')) {
      const [namespace, entityKey] = params;
      const row = this.records.get(`${namespace}\0${entityKey}`);
      return row ? [row] : [];
    }
    if (sql.startsWith('SELECT namespace, entity_key, payload')) {
      const [since, limit] = params;
      return [...this.records.values()]
        .filter((r) => r.revision > since)
        .sort((a, b) => a.revision - b.revision)
        .slice(0, limit);
    }
    throw new Error(`Unsupported query SQL in fake D1: ${sql}`);
  }
}

function makeEnv() {
  return {
    DB: new FakeD1Database(),
    SYNC_TOKEN: 'super-secret-token-123',
  };
}

function authedRequest(path, { method = 'GET', body, token = 'super-secret-token-123' } = {}) {
  const headers = new Headers();
  if (token) headers.set('Authorization', `Bearer ${token}`);
  if (body !== undefined) headers.set('Content-Type', 'application/json');
  return new Request(`https://sync.example.com${path}`, {
    method,
    headers,
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
}

test('rejects missing or invalid bearer token', async () => {
  const env = makeEnv();
  const r1 = await worker.fetch(authedRequest('/api/v1/sync/status', { token: '' }), env);
  assert.equal(r1.status, 401);
  const r2 = await worker.fetch(authedRequest('/api/v1/sync/status', { token: 'wrong' }), env);
  assert.equal(r2.status, 401);
});

test('supports incremental push, pull cursor, watched union, and browseOnly guard', async () => {
  const env = makeEnv();

  // 1. Device A pushes reading progress and watched episodes.
  const pushA = await worker.fetch(
    authedRequest('/api/v1/sync/push', {
      method: 'POST',
      body: {
        deviceId: 'dev-iphone',
        deviceName: 'iPhone',
        platform: 'ios',
        changes: [
          {
            namespace: 'history',
            entityKey: 'fanqie/book:1001',
            clientTime: 1000,
            payload: {
              id: '1001',
              kind: 'book',
              source: 'fanqie',
              title: '测试小说',
              chapterId: 'ch-128',
              episode: 127,
              textOffset: 540,
              progress: 0.65,
              time: 1000,
            },
          },
          {
            namespace: 'watched',
            entityKey: 'drama-99',
            clientTime: 1000,
            payload: {
              id: 'drama-99',
              episodes: { ep1: 1000, ep2: 1001 },
            },
          },
        ],
      },
    }),
    env,
  );
  assert.equal(pushA.status, 200);
  const pushAJson = await pushA.json();
  assert.equal(pushAJson.accepted, 2);
  assert.equal(pushAJson.latestRevision, 2);

  // 2. Device B sends browseOnly touch (must NOT clobber Device A progress) and extra watched episode.
  const pushB = await worker.fetch(
    authedRequest('/api/v1/sync/push', {
      method: 'POST',
      body: {
        deviceId: 'dev-tv',
        deviceName: '客厅电视',
        platform: 'android_tv',
        changes: [
          {
            namespace: 'history',
            entityKey: 'fanqie/book:1001',
            clientTime: 2000,
            browseOnly: true,
            payload: {
              id: '1001',
              kind: 'book',
              source: 'fanqie',
              title: '测试小说',
              episode: 0,
              progress: 0,
              time: 2000,
            },
          },
          {
            namespace: 'watched',
            entityKey: 'drama-99',
            clientTime: 2000,
            payload: {
              id: 'drama-99',
              episodes: { ep3: 2000 },
            },
          },
        ],
      },
    }),
    env,
  );
  const pushBJson = await pushB.json();
  assert.equal(pushBJson.accepted, 1);
  assert.equal(pushBJson.skipped, 1);
  assert.equal(pushBJson.latestRevision, 3);

  // 3. Pull from since=0 gets merged watched union and intact history.
  const pullRes = await worker.fetch(authedRequest('/api/v1/sync/pull?since=0'), env);
  const pullJson = await pullRes.json();
  assert.equal(pullJson.latestRevision, 3);
  assert.equal(pullJson.hasMore, false);
  const hist = pullJson.records.find((r) => r.namespace === 'history');
  assert.equal(hist.payload.chapterId, 'ch-128');
  assert.equal(hist.deviceName, 'iPhone');
  const watched = pullJson.records.find((r) => r.namespace === 'watched');
  assert.deepEqual(Object.keys(watched.payload.episodes).sort(), ['ep1', 'ep2', 'ep3']);

  // 4. Status reflects both devices.
  const statusRes = await worker.fetch(authedRequest('/api/v1/sync/status'), env);
  const statusJson = await statusRes.json();
  assert.equal(statusJson.devices.length, 2);
  assert.equal(statusJson.counts.history, 1);
});
