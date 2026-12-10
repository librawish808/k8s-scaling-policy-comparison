// Web traffic validation scenario: sends A, B and C requests at the same time.
// Each service gets its own request rate per phase (open model): normal -> ramp -> spike -> recovery.
// The traffic profile (rates and phase lengths) is read from PROFILE_FILE.
import http from 'k6/http';
import { check } from 'k6';
import exec from 'k6/execution';

const NAMESPACE = __ENV.NAMESPACE || 'k8s-project';
const PROFILE = JSON.parse(open(__ENV.PROFILE_FILE || '/scripts/profile.json'));
const RESULT_FILE = __ENV.RESULT_FILE || 'web-traffic-summary.json';

// Same targets, request sizes and p95 limits (T) as monitoring/k6/run-job.sh.
const SERVICES = {
  a: {
    url: `http://service-a.${NAMESPACE}.svc.cluster.local:80/work?iterations=25000`,
    name: 'service-a-cpu',
    p95LimitMs: 200,
  },
  b: {
    url: `http://service-b.${NAMESPACE}.svc.cluster.local:8000/work?size_mb=20`,
    name: 'service-b-memory',
    p95LimitMs: 2000,
  },
  c: {
    url: `http://service-c.${NAMESPACE}.svc.cluster.local:8000/work?rows=100000`,
    name: 'service-c-db',
    p95LimitMs: 200,
  },
};

const PHASES = ['normal', 'ramp', 'spike', 'recovery'];
const SEC = PROFILE.seconds;
const START = {
  normal: 0,
  ramp: SEC.normal,
  spike: SEC.normal + SEC.ramp,
  recovery: SEC.normal + SEC.ramp + SEC.spike,
};

function buildScenarios() {
  const scenarios = {};
  for (const [key, rates] of Object.entries(PROFILE.services)) {
    if (!SERVICES[key]) {
      throw new Error(`unknown service in profile: ${key}`);
    }
    const vus = rates.vus || {};
    const base = {
      preAllocatedVUs: vus.pre || 10,
      maxVUs: vus.max || 100,
      exec: 'hit',
    };
    const add = (phase, spec) => {
      if (SEC[phase] <= 0) {
        return;
      }
      scenarios[`${key}_${phase}`] = Object.assign({}, base, spec, {
        startTime: `${START[phase]}s`,
        tags: { service: key, phase },
      });
    };
    if (rates.normal > 0) {
      add('normal', { executor: 'constant-arrival-rate', rate: rates.normal, timeUnit: '1s', duration: `${SEC.normal}s` });
    }
    if (rates.ramp_to > 0) {
      add('ramp', {
        executor: 'ramping-arrival-rate',
        startRate: rates.normal,
        timeUnit: '1s',
        stages: [{ target: rates.ramp_to, duration: `${SEC.ramp}s` }],
      });
    }
    if (rates.spike > 0) {
      add('spike', { executor: 'constant-arrival-rate', rate: rates.spike, timeUnit: '1s', duration: `${SEC.spike}s` });
    }
    if (rates.recovery > 0) {
      add('recovery', { executor: 'constant-arrival-rate', rate: rates.recovery, timeUnit: '1s', duration: `${SEC.recovery}s` });
    }
  }
  return scenarios;
}

function buildThresholds(scenarios) {
  // Thresholds make k6 keep per-service, per-phase sub-metrics in the summary.
  const thresholds = { 'http_req_duration{phase:spike}': ['p(95)<100000'] };
  for (const name of Object.keys(scenarios)) {
    const [key, phase] = name.split('_');
    const limit = SERVICES[key].p95LimitMs;
    thresholds[`http_req_duration{service:${key},phase:${phase}}`] = [`p(95)<${limit}`];
    thresholds[`http_req_failed{service:${key},phase:${phase}}`] = ['rate<0.01'];
    thresholds[`dropped_iterations{service:${key},phase:${phase}}`] = ['count<1'];
  }
  return thresholds;
}

const SCENARIOS = buildScenarios();

export const options = {
  scenarios: SCENARIOS,
  thresholds: buildThresholds(SCENARIOS),
  noConnectionReuse: true,
  summaryTrendStats: ['avg', 'min', 'med', 'max', 'p(90)', 'p(95)', 'p(99)', 'count'],
};

export function setup() {
  // Wall-clock start of the scenarios, used to line up k6 phases with the watch log.
  return { start_ms: Date.now() };
}

export function hit() {
  const key = exec.scenario.name.split('_')[0];
  const svc = SERVICES[key];
  const response = http.get(svc.url);
  check(response, {
    'status is 2xx': (r) => r.status >= 200 && r.status < 300,
    'response service matches target': (r) => {
      try {
        return r.json('service') === svc.name;
      } catch (_) {
        return false;
      }
    },
  });
}

export function handleSummary(data) {
  data.test_config = { profile: PROFILE, services: SERVICES, phase_start_seconds: START, start_ms: data.setup_data ? data.setup_data.start_ms : null };
  const lines = [`profile=${PROFILE.name}`];
  for (const key of Object.keys(PROFILE.services)) {
    for (const phase of PHASES) {
      const d = data.metrics[`http_req_duration{service:${key},phase:${phase}}`];
      const f = data.metrics[`http_req_failed{service:${key},phase:${phase}}`];
      if (!d) {
        continue;
      }
      lines.push(`${key} ${phase} count=${d.values.count} p95_ms=${d.values['p(95)'].toFixed(1)} error_rate=${f ? f.values.rate : 'null'}`);
    }
  }
  return {
    stdout: `${lines.join('\n')}\n`,
    [RESULT_FILE]: JSON.stringify(data, null, 2),
  };
}
