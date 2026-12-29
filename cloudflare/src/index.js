/**
 * External daily scheduler for Moechan-X/yiban-dispatch.
 *
 * Cloudflare Cron Trigger invokes `scheduled()`. The Worker checks whether
 * today's (Beijing time) yiban-daily workflow run is queued/running, or whether
 * today's status.json is already complete. If not, it calls GitHub's
 * workflow_dispatch API.
 *
 * Required secret: GITHUB_PAT (fine-grained PAT, Actions: Read and write,
 * Contents: Read).
 */

const BEIJING_OFFSET_MS = 8 * 60 * 60 * 1000;
const DEFAULT_REF = 'main';

function beijingDayStartMs(nowMs) {
  const shifted = new Date(nowMs + BEIJING_OFFSET_MS);
  return (
    Date.UTC(
      shifted.getUTCFullYear(),
      shifted.getUTCMonth(),
      shifted.getUTCDate(),
    ) - BEIJING_OFFSET_MS
  );
}

function config(env) {
  return {
    token: (env.GITHUB_PAT || '').trim(),
    owner: env.GITHUB_OWNER || 'Moechan-X',
    repo: env.GITHUB_REPO || 'yiban-dispatch',
    workflow: env.GITHUB_WORKFLOW || 'yiban-daily.yml',
    ref: env.GITHUB_REF || DEFAULT_REF,
  };
}

function githubHeaders(token, extra = {}) {
  return {
    Authorization: `Bearer ${token}`,
    Accept: 'application/vnd.github+json',
    'X-GitHub-Api-Version': '2022-11-28',
    'User-Agent': 'yiban-daily-scheduler',
    ...extra,
  };
}

function beijingDateString(nowMs) {
  return new Date(nowMs + BEIJING_OFFSET_MS).toISOString().slice(0, 10);
}

async function fetchStatus(cfg) {
  const url =
    `https://api.github.com/repos/${encodeURIComponent(cfg.owner)}/${encodeURIComponent(cfg.repo)}` +
    `/contents/status.json?ref=${encodeURIComponent(cfg.ref)}`;

  const res = await fetch(url, { headers: githubHeaders(cfg.token) });
  if (!res.ok) {
    const detail = (await res.text()).slice(0, 300);
    throw new Error(`GitHub get status.json failed: HTTP ${res.status} ${detail}`);
  }

  const data = await res.json();
  if (!data || data.encoding !== 'base64' || typeof data.content !== 'string') {
    throw new Error('GitHub get status.json failed: unexpected response');
  }

  const binary = atob(data.content.replace(/\s+/g, ''));
  const bytes = Uint8Array.from(binary, (ch) => ch.charCodeAt(0));
  return JSON.parse(new TextDecoder().decode(bytes));
}

async function fetchTodayRuns(cfg, sinceMs) {
  const url =
    `https://api.github.com/repos/${encodeURIComponent(cfg.owner)}/${encodeURIComponent(cfg.repo)}` +
    `/actions/workflows/${encodeURIComponent(cfg.workflow)}/runs?per_page=50`;

  const res = await fetch(url, { headers: githubHeaders(cfg.token) });
  if (!res.ok) {
    const detail = (await res.text()).slice(0, 300);
    throw new Error(`GitHub list runs failed: HTTP ${res.status} ${detail}`);
  }

  const data = await res.json();
  const runs = Array.isArray(data.workflow_runs) ? data.workflow_runs : [];
  return runs.filter((run) => {
    const created = Date.parse(run.created_at);
    return Number.isFinite(created) && created >= sinceMs;
  });
}

async function dispatchWorkflow(cfg) {
  const url =
    `https://api.github.com/repos/${encodeURIComponent(cfg.owner)}/${encodeURIComponent(cfg.repo)}` +
    `/actions/workflows/${encodeURIComponent(cfg.workflow)}/dispatches`;

  const body = JSON.stringify({ ref: cfg.ref });
  let lastError;

  for (let attempt = 1; attempt <= 3; attempt += 1) {
    try {
      const res = await fetch(url, {
        method: 'POST',
        headers: githubHeaders(cfg.token, { 'Content-Type': 'application/json' }),
        body,
      });

      if (res.status === 204 || res.status === 200) {
        return { attempt };
      }

      const detail = (await res.text()).slice(0, 300);
      lastError = new Error(`GitHub dispatch failed: HTTP ${res.status} ${detail}`);

      // Auth/validation errors are not fixed by retrying.
      if (res.status >= 400 && res.status < 500 && res.status !== 429) {
        break;
      }
    } catch (err) {
      lastError = err;
    }

    if (attempt < 3) {
      await new Promise((resolve) => setTimeout(resolve, attempt * 1000));
    }
  }

  throw lastError || new Error('GitHub dispatch failed');
}

export async function runScheduler(env, nowMs = Date.now()) {
  const cfg = config(env);
  if (!cfg.token) {
    throw new Error('GITHUB_PAT secret is not configured');
  }

  const sinceMs = beijingDayStartMs(nowMs);
  const sinceIso = new Date(sinceMs).toISOString();

  const runs = await fetchTodayRuns(cfg, sinceMs);
  const activeRuns = runs.filter((run) => run.status !== 'completed');
  const successfulRuns = runs.filter(
    (run) => run.status === 'completed' && run.conclusion === 'success',
  );
  const today = beijingDateString(nowMs);

  let alreadyComplete = false;
  if (successfulRuns.length > 0) {
    try {
      const status = await fetchStatus(cfg);
      alreadyComplete = Boolean(
        status && status.date === today && status.complete === true,
      );
      console.log(
        JSON.stringify({
          event: 'status_checked',
          date: status && status.date,
          complete: status && status.complete,
          runId: status && status.runId,
        }),
      );
    } catch (err) {
      // A successful run exists but status.json cannot be read: skip to avoid a duplicate trigger.
      alreadyComplete = true;
      console.log(
        JSON.stringify({
          event: 'status_unavailable',
          error: String(err).slice(0, 300),
          fallback: 'skip',
        }),
      );
    }
  }

  if (activeRuns.length > 0 || alreadyComplete) {
    const reason = activeRuns.length > 0 ? 'run_in_progress_today' : 'already_complete_today';
    console.log(
      JSON.stringify({
        event: 'skip',
        reason,
        since: sinceIso,
        runs: runs.map((run) => ({
          id: run.id,
          event: run.event,
          status: run.status,
          conclusion: run.conclusion,
          created_at: run.created_at,
        })),
      }),
    );
    return { action: 'skipped', since: sinceIso, reason };
  }

  const { attempt } = await dispatchWorkflow(cfg);
  console.log(
    JSON.stringify({
      event: 'dispatched',
      since: sinceIso,
      ref: cfg.ref,
      attempt,
      previousRunsToday: runs.length,
    }),
  );
  return { action: 'dispatched', since: sinceIso, attempt };
}

export default {
  async scheduled(controller, env) {
    const nowMs = controller && controller.scheduledTime ? controller.scheduledTime : Date.now();
    await runScheduler(env, nowMs);
  },

  async fetch() {
    return new Response(
      JSON.stringify({
        service: 'yiban-daily-scheduler',
        status: 'ok',
        now: new Date().toISOString(),
      }),
      {
        status: 200,
        headers: {
          'content-type': 'application/json; charset=utf-8',
          'cache-control': 'no-store',
        },
      },
    );
  },
};
