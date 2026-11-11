import http from 'k6/http';
import { check } from 'k6';
import encoding from 'k6/encoding';

const BASE_URL = __ENV.BASE_URL || 'http://localhost:8000';
const ENDPOINT = __ENV.ENDPOINT || '/work';
const METHOD = (__ENV.METHOD || 'POST').toUpperCase();
const PAYLOAD = __ENV.PAYLOAD_BASE64
  ? encoding.b64decode(__ENV.PAYLOAD_BASE64, 'std', 's')
  : (__ENV.PAYLOAD || JSON.stringify({ delay_ms: 20 }));
const SERVICE_NAME = __ENV.SERVICE_NAME || 'mock';
const P95_LIMIT_MS = Number(__ENV.P95_LIMIT_MS || 1000);

export const options = {
  vus: 1,
  iterations: 3,
  thresholds: {
    http_req_failed: ['rate<0.01'],
    http_req_duration: [`p(95)<${P95_LIMIT_MS}`],
  },
};

export default function () {
  const params = {
    headers: { 'Content-Type': 'application/json' },
    tags: { service: SERVICE_NAME, phase: 'smoke' },
  };

  const body = METHOD === 'GET' || METHOD === 'HEAD' ? null : PAYLOAD;
  const response = http.request(METHOD, `${BASE_URL}${ENDPOINT}`, body, params);

  if (response.status < 200 || response.status >= 300) {
    console.error(
      `smoke request failed: ${METHOD} ${BASE_URL}${ENDPOINT} ` +
        `status=${response.status} error=${response.error || 'none'} body=${response.body}`,
    );
  }

  check(response, {
    'status is 2xx': (r) => r.status >= 200 && r.status < 300,
    'response service matches target': (r) => {
      try {
        return r.json('service') === SERVICE_NAME;
      } catch (_) {
        return false;
      }
    },
  });
}

