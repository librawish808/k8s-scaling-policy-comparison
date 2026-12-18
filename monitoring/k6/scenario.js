import http from 'k6/http';
import { check } from 'k6';
import encoding from 'k6/encoding';
import exec from 'k6/execution';

const BASE_URL = __ENV.BASE_URL || 'http://localhost:8000';
const ENDPOINT = __ENV.ENDPOINT || '/work';
const METHOD = (__ENV.METHOD || 'POST').toUpperCase();
const PAYLOAD = __ENV.PAYLOAD_BASE64
  ? encoding.b64decode(__ENV.PAYLOAD_BASE64, 'std', 's')
  : (__ENV.PAYLOAD || JSON.stringify({ delay_ms: 20 }));
const SERVICE_NAME = __ENV.SERVICE_NAME || 'mock';

const NORMAL_RATE = Number(__ENV.NORMAL_RATE || 5);
const SPIKE_RATE = Number(__ENV.SPIKE_RATE || 15);
const RECOVERY_RATE = Number(__ENV.RECOVERY_RATE || NORMAL_RATE);

const NORMAL_SECONDS = Number(__ENV.NORMAL_SECONDS || 15);
const SPIKE_SECONDS = Number(__ENV.SPIKE_SECONDS || 15);
const RECOVERY_SECONDS = Number(__ENV.RECOVERY_SECONDS || 20);

const PRE_ALLOCATED_VUS = Number(__ENV.PRE_ALLOCATED_VUS || 20);
const MAX_VUS = Number(__ENV.MAX_VUS || 100);
const P95_LIMIT_MS = Number(__ENV.P95_LIMIT_MS || 1000);
const RESULT_FILE = __ENV.RESULT_FILE || `results/${SERVICE_NAME}-scenario-summary.json`;

export const options = {
  // New connection per request so Pods added by HPA receive traffic (decision 16, 2026-12-09).
  noConnectionReuse: true,
  scenarios: {
    normal: {
      executor: 'constant-arrival-rate',
      rate: NORMAL_RATE,
      timeUnit: '1s',
      duration: `${NORMAL_SECONDS}s`,
      preAllocatedVUs: PRE_ALLOCATED_VUS,
      maxVUs: MAX_VUS,
      exec: 'sendWork',
      tags: { phase: 'normal', service: SERVICE_NAME },
    },
    spike: {
      executor: 'constant-arrival-rate',
      startTime: `${NORMAL_SECONDS}s`,
      rate: SPIKE_RATE,
      timeUnit: '1s',
      duration: `${SPIKE_SECONDS}s`,
      preAllocatedVUs: PRE_ALLOCATED_VUS,
      maxVUs: MAX_VUS,
      exec: 'sendWork',
      tags: { phase: 'spike', service: SERVICE_NAME },
    },
    recovery: {
      executor: 'constant-arrival-rate',
      startTime: `${NORMAL_SECONDS + SPIKE_SECONDS}s`,
      rate: RECOVERY_RATE,
      timeUnit: '1s',
      duration: `${RECOVERY_SECONDS}s`,
      preAllocatedVUs: PRE_ALLOCATED_VUS,
      maxVUs: MAX_VUS,
      exec: 'sendWork',
      tags: { phase: 'recovery', service: SERVICE_NAME },
    },
  },
  thresholds: {
    dropped_iterations: ['count<1'],
    http_req_failed: ['rate<0.01'],
    http_req_duration: [`p(95)<${P95_LIMIT_MS}`],
    'http_req_failed{phase:normal}': ['rate<0.01'],
    'http_req_failed{phase:spike}': ['rate<0.01'],
    'http_req_failed{phase:recovery}': ['rate<0.01'],
    'http_req_duration{phase:normal}': [`p(95)<${P95_LIMIT_MS}`],
    'http_req_duration{phase:spike}': [`p(95)<${P95_LIMIT_MS}`],
    'http_req_duration{phase:recovery}': [`p(95)<${P95_LIMIT_MS}`],
    checks: ['rate>0.99'],
  },
};

export function sendWork() {
  const phase = exec.scenario.name;
  const params = {
    headers: { 'Content-Type': 'application/json' },
    tags: { phase, service: SERVICE_NAME },
  };

  const body = METHOD === 'GET' || METHOD === 'HEAD' ? null : PAYLOAD;
  const response = http.request(METHOD, `${BASE_URL}${ENDPOINT}`, body, params);

  check(response, {
    'status is 2xx': (r) => r.status >= 200 && r.status < 300,
    'response service matches target': (r) => {
      try {
        return r.json('service') === SERVICE_NAME;
      } catch (_) {
        return false;
      }
    },
  }, { phase, service: SERVICE_NAME });
}

export function handleSummary(data) {
  data.test_config = {
    base_url: BASE_URL,
    endpoint: ENDPOINT,
    method: METHOD,
    service_name: SERVICE_NAME,
    normal_rate: NORMAL_RATE,
    spike_rate: SPIKE_RATE,
    recovery_rate: RECOVERY_RATE,
    normal_seconds: NORMAL_SECONDS,
    spike_seconds: SPIKE_SECONDS,
    recovery_seconds: RECOVERY_SECONDS,
    p95_limit_ms: P95_LIMIT_MS,
    pre_allocated_vus: PRE_ALLOCATED_VUS,
    max_vus: MAX_VUS,
  };

  const summary = JSON.stringify(data, null, 2);
  return {
    stdout: `${summary}\n`,
    [RESULT_FILE]: summary,
  };
}

