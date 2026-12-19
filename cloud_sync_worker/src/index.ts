/**
 * Cloudflare Workers + D1 personal incremental sync backend for novel-sound-fork.
 *
 * Free tier safe: uses only Workers + D1 (no R2, no credit card required).
 * Protocol:
 *   GET  /api/v1/sync/status
 *   GET  /api/v1/sync/pull?since=<revision>&limit=<1..1000>
 *   POST /api/v1/sync/push
 *   POST /api/v1/sync/reset   (requires {"confirm":"RESET_ALL"})
 */

export interface Env {
  DB: D1Database;
  SYNC_TOKEN: string;
}

interface IncomingChange {
  namespace: string;
  entityKey: string;
  payload?: Record<string, unknown> | null;
  deleted?: boolean;
  clientTime?: number;
  browseOnly?: boolean;
}

interface PushBody {
  deviceId?: string;
  deviceName?: string;
  platform?: string;
  changes?: IncomingChange[];
}

interface StoredRecordRow {
  namespace: string;
  entity_key: string;
  payload: string | null;
  deleted: number;
  revision: number;
  client_time: number;
  server_time: number;
  device_id: string;
  device_name: string;
}

const ALLOWED_NAMESPACES = new Set([
  'history',
  'watched',
  'shelf',
  'shelf_groups',
  'reader_marks',
  'read_time',
  'legado_sources',
  'legado_books',
  'search_history',
  'digg',
  'text_replacements',
  'preferences',
]);

const MAX_CHANGES_PER_PUSH = 500;
const MAX_KEY_LENGTH = 256;
const MAX_PAYLOAD_BYTES = 512 * 1024; // 512 KB per entity (generous for legado_sources)

function corsHeaders(): Record<string, string> {
  return {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
    'Access-Control-Allow-Headers': 'Authorization, Content-Type',
    'Cache-Control': 'no-store',
  };
}

function jsonResponse(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      ...corsHeaders(),
    },
  });
}

function constantTimeEqual(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const ab = enc.encode(a);
  const bb = enc.encode(b);
  if (ab.length !== bb.length) {
    let diff = 1;
    for (let i = 0; i < ab.length; i++) {
      diff |= ab[i] ^ (bb[i % Math.max(bb.length, 1)] ?? 0);
    }
    return diff === 0;
  }
  let diff = 0;
  for (let i = 0; i < ab.length; i++) {
    diff |= ab[i] ^ bb[i];
  }
  return diff === 0;
}

function isAuthorized(request: Request, env: Env): boolean {
  const expected = (env.SYNC_TOKEN ?? '').trim();
  if (!expected) return false;
  const header = request.headers.get('Authorization') ?? '';
  if (!header.startsWith('Bearer ')) return false;
  const provided = header.slice('Bearer '.length).trim();
  return provided.length > 0 && constantTimeEqual(provided, expected);
}

function sanitizeString(value: unknown, maxLen: number, fallback = ''): string {
  if (typeof value !== 'string') return fallback;
  const trimmed = value.trim();
  return trimmed.length > maxLen ? trimmed.slice(0, maxLen) : trimmed;
}

function parseNonNegativeInt(value: unknown, fallback = 0): number {
  if (typeof value === 'number' && Number.isFinite(value) && value >= 0) {
    return Math.floor(value);
  }
  if (typeof value === 'string' && /^\d+$/.test(value)) {
    const parsed = Number(value);
    if (Number.isSafeInteger(parsed) && parsed >= 0) return parsed;
  }
  return fallback;
}

function safeParseJsonObject(raw: string | null): Record<string, unknown> | null {
  if (!raw) return null;
  try {
    const parsed = JSON.parse(raw);
    if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
      return parsed as Record<string, unknown>;
    }
  } catch {
    // Ignore malformed legacy payload
  }
  return null;
}

function hasProgressDepth(payload: Record<string, unknown> | null): boolean {
  if (!payload) return false;
  const episode = typeof payload.episode === 'number' ? payload.episode : 0;
  const position = typeof payload.position === 'number' ? payload.position : 0;
  const textOffset = typeof payload.textOffset === 'number' ? payload.textOffset : 0;
  const progress = typeof payload.progress === 'number' ? payload.progress : 0;
  return episode > 0 || position > 0 || textOffset > 0 || progress > 0;
}

function mergeWatchedPayload(
  existing: Record<string, unknown> | null,
  incoming: Record<string, unknown>,
): Record<string, unknown> {
  const merged: Record<string, number> = {};
  const existingEps =
    existing && typeof existing.episodes === 'object' && existing.episodes !== null
      ? (existing.episodes as Record<string, unknown>)
      : {};
  const incomingEps =
    typeof incoming.episodes === 'object' && incoming.episodes !== null
      ? (incoming.episodes as Record<string, unknown>)
      : {};

  for (const [vid, ts] of Object.entries(existingEps)) {
    merged[vid] = parseNonNegativeInt(ts, 0);
  }
  for (const [vid, ts] of Object.entries(incomingEps)) {
    const nextTs = parseNonNegativeInt(ts, 0);
    merged[vid] = Math.max(merged[vid] ?? 0, nextTs);
  }
  return {
    ...incoming,
    episodes: merged,
  };
}

function mergeReadTimePayload(
  existing: Record<string, unknown> | null,
  incoming: Record<string, unknown>,
): Record<string, unknown> {
  const prevSeconds =
    existing && typeof existing.seconds === 'number' && Number.isFinite(existing.seconds)
      ? existing.seconds
      : 0;
  const nextSeconds =
    typeof incoming.seconds === 'number' && Number.isFinite(incoming.seconds)
      ? incoming.seconds
      : 0;
  return {
    ...existing,
    ...incoming,
    seconds: Math.max(prevSeconds, nextSeconds),
  };
}

async function ensureSchema(db: D1Database): Promise<void> {
  await db
    .prepare('INSERT OR IGNORE INTO sync_state (id, current_revision) VALUES (1, 0)')
    .run();
}

async function getLatestRevision(db: D1Database): Promise<number> {
  const row = await db
    .prepare('SELECT current_revision FROM sync_state WHERE id = 1')
    .first<{ current_revision: number }>();
  return row?.current_revision ?? 0;
}

async function handleStatus(env: Env): Promise<Response> {
  await ensureSchema(env.DB);
  const latestRevision = await getLatestRevision(env.DB);
  const countsResult = await env.DB.prepare(
    'SELECT namespace, COUNT(*) AS count FROM sync_records WHERE deleted = 0 GROUP BY namespace',
  ).all<{ namespace: string; count: number }>();
  const devicesResult = await env.DB.prepare(
    'SELECT device_id, device_name, platform, last_sync_at, last_revision FROM sync_devices ORDER BY last_sync_at DESC LIMIT 32',
  ).all<{
    device_id: string;
    device_name: string;
    platform: string;
    last_sync_at: number;
    last_revision: number;
  }>();

  const counts: Record<string, number> = {};
  for (const row of countsResult.results ?? []) {
    counts[row.namespace] = row.count;
  }

  return jsonResponse({
    ok: true,
    version: 1,
    serverTime: Date.now(),
    latestRevision,
    counts,
    devices: (devicesResult.results ?? []).map((d) => ({
      deviceId: d.device_id,
      deviceName: d.device_name,
      platform: d.platform,
      lastSyncAt: d.last_sync_at,
      lastRevision: d.last_revision,
    })),
  });
}

async function handlePull(request: Request, env: Env): Promise<Response> {
  await ensureSchema(env.DB);
  const url = new URL(request.url);
  const since = parseNonNegativeInt(url.searchParams.get('since'), 0);
  const limit = Math.min(
    Math.max(parseNonNegativeInt(url.searchParams.get('limit'), 500), 1),
    1000,
  );

  const latestRevision = await getLatestRevision(env.DB);
  const rowsResult = await env.DB.prepare(
    `SELECT namespace, entity_key, payload, deleted, revision, client_time, server_time, device_id, device_name
     FROM sync_records
     WHERE revision > ?
     ORDER BY revision ASC
     LIMIT ?`,
  )
    .bind(since, limit + 1)
    .all<StoredRecordRow>();

  const rows = rowsResult.results ?? [];
  const hasMore = rows.length > limit;
  const page = hasMore ? rows.slice(0, limit) : rows;
  const nextSince =
    page.length > 0 ? page[page.length - 1].revision : Math.max(since, latestRevision);

  return jsonResponse({
    ok: true,
    serverTime: Date.now(),
    latestRevision,
    nextSince,
    hasMore,
    records: page.map((r) => ({
      namespace: r.namespace,
      entityKey: r.entity_key,
      payload: r.deleted ? null : safeParseJsonObject(r.payload),
      deleted: r.deleted === 1,
      revision: r.revision,
      clientTime: r.client_time,
      serverTime: r.server_time,
      deviceId: r.device_id,
      deviceName: r.device_name,
    })),
  });
}

async function handlePush(request: Request, env: Env): Promise<Response> {
  await ensureSchema(env.DB);

  let body: PushBody;
  try {
    body = (await request.json()) as PushBody;
  } catch {
    return jsonResponse({ ok: false, error: 'Invalid JSON body' }, 400);
  }

  const deviceId = sanitizeString(body.deviceId, 64);
  if (!deviceId) {
    return jsonResponse({ ok: false, error: 'Missing deviceId' }, 400);
  }
  const deviceName = sanitizeString(body.deviceName, 64, 'Unknown Device');
  const platform = sanitizeString(body.platform, 32, 'unknown');
  const changes = Array.isArray(body.changes) ? body.changes : [];
  if (changes.length > MAX_CHANGES_PER_PUSH) {
    return jsonResponse(
      { ok: false, error: `Too many changes in one push (max ${MAX_CHANGES_PER_PUSH})` },
      400,
    );
  }

  const now = Date.now();
  let currentRevision = await getLatestRevision(env.DB);
  let accepted = 0;
  let skipped = 0;
  const statements: D1PreparedStatement[] = [];

  for (const change of changes) {
    const namespace = sanitizeString(change.namespace, 64);
    const entityKey = sanitizeString(change.entityKey, MAX_KEY_LENGTH);
    if (!ALLOWED_NAMESPACES.has(namespace) || !entityKey) {
      skipped++;
      continue;
    }

    const deleted = change.deleted === true;
    const clientTime = parseNonNegativeInt(change.clientTime, now);
    const existingRow = await env.DB.prepare(
      'SELECT payload, deleted, client_time, server_time, device_id FROM sync_records WHERE namespace = ? AND entity_key = ?',
    )
      .bind(namespace, entityKey)
      .first<{
        payload: string | null;
        deleted: number;
        client_time: number;
        server_time: number;
        device_id: string;
      }>();

    let finalPayload: Record<string, unknown> | null =
      !deleted && change.payload && typeof change.payload === 'object' && !Array.isArray(change.payload)
        ? change.payload
        : null;

    if (!deleted && finalPayload === null) {
      skipped++;
      continue;
    }

    const existingPayload = existingRow && existingRow.deleted === 0
      ? safeParseJsonObject(existingRow.payload)
      : null;

    // Anti-regression guard: a browse-only touch must never clobber real reading/playback progress.
    if (
      namespace === 'history' &&
      !deleted &&
      change.browseOnly === true &&
      existingPayload &&
      hasProgressDepth(existingPayload)
    ) {
      skipped++;
      continue;
    }

    // Domain-specific commutative merges.
    if (!deleted && finalPayload) {
      if (namespace === 'watched' && existingPayload) {
        finalPayload = mergeWatchedPayload(existingPayload, finalPayload);
      } else if (namespace === 'read_time' && existingPayload) {
        finalPayload = mergeReadTimePayload(existingPayload, finalPayload);
      }
    }

    const serialized = deleted ? null : JSON.stringify(finalPayload);
    if (serialized && new TextEncoder().encode(serialized).length > MAX_PAYLOAD_BYTES) {
      skipped++;
      continue;
    }

    // Avoid bumping revision when payload & deleted flag are byte-identical.
    if (
      existingRow &&
      existingRow.deleted === (deleted ? 1 : 0) &&
      existingRow.payload === serialized
    ) {
      skipped++;
      continue;
    }

    currentRevision += 1;
    accepted += 1;
    statements.push(
      env.DB.prepare(
        `INSERT INTO sync_records (
           namespace, entity_key, payload, deleted, revision,
           client_time, server_time, device_id, device_name
         ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(namespace, entity_key) DO UPDATE SET
           payload = excluded.payload,
           deleted = excluded.deleted,
           revision = excluded.revision,
           client_time = excluded.client_time,
           server_time = excluded.server_time,
           device_id = excluded.device_id,
           device_name = excluded.device_name`,
      ).bind(
        namespace,
        entityKey,
        serialized,
        deleted ? 1 : 0,
        currentRevision,
        clientTime,
        now,
        deviceId,
        deviceName,
      ),
    );
  }

  if (accepted > 0) {
    statements.push(
      env.DB.prepare('UPDATE sync_state SET current_revision = ? WHERE id = 1').bind(
        currentRevision,
      ),
    );
  }

  statements.push(
    env.DB.prepare(
      `INSERT INTO sync_devices (device_id, device_name, platform, last_sync_at, last_revision)
       VALUES (?, ?, ?, ?, ?)
       ON CONFLICT(device_id) DO UPDATE SET
         device_name = excluded.device_name,
         platform = excluded.platform,
         last_sync_at = excluded.last_sync_at,
         last_revision = excluded.last_revision`,
    ).bind(deviceId, deviceName, platform, now, currentRevision),
  );

  if (statements.length > 0) {
    await env.DB.batch(statements);
  }

  return jsonResponse({
    ok: true,
    serverTime: now,
    latestRevision: currentRevision,
    accepted,
    skipped,
  });
}

async function handleReset(request: Request, env: Env): Promise<Response> {
  let body: { confirm?: string };
  try {
    body = (await request.json()) as { confirm?: string };
  } catch {
    return jsonResponse({ ok: false, error: 'Invalid JSON body' }, 400);
  }
  if (body.confirm !== 'RESET_ALL') {
    return jsonResponse({ ok: false, error: 'Confirmation required' }, 400);
  }
  await env.DB.batch([
    env.DB.prepare('DELETE FROM sync_records'),
    env.DB.prepare('DELETE FROM sync_devices'),
    env.DB.prepare('UPDATE sync_state SET current_revision = 0 WHERE id = 1'),
  ]);
  return jsonResponse({ ok: true, latestRevision: 0 });
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: corsHeaders() });
    }

    const url = new URL(request.url);
    if (url.pathname === '/health') {
      return jsonResponse({ ok: true, service: 'novel-sound-sync' });
    }

    if (!isAuthorized(request, env)) {
      return jsonResponse({ ok: false, error: 'Unauthorized' }, 401);
    }

    try {
      if (request.method === 'GET' && url.pathname === '/api/v1/sync/status') {
        return await handleStatus(env);
      }
      if (request.method === 'GET' && url.pathname === '/api/v1/sync/pull') {
        return await handlePull(request, env);
      }
      if (request.method === 'POST' && url.pathname === '/api/v1/sync/push') {
        return await handlePush(request, env);
      }
      if (request.method === 'POST' && url.pathname === '/api/v1/sync/reset') {
        return await handleReset(request, env);
      }
      return jsonResponse({ ok: false, error: 'Not Found' }, 404);
    } catch (err) {
      const message = err instanceof Error ? err.message : 'Internal Server Error';
      return jsonResponse({ ok: false, error: message }, 500);
    }
  },
};
