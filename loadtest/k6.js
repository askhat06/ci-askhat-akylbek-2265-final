// Load test for the HPA (50% CPU) and the MIG autoscaler (60% CPU).
//   docker run --rm -i -e BASE_URL=https://<ip-dashes>.sslip.io grafana/k6 run - < loadtest/k6.js
// Mix: mostly reads, some writes, and the CPU-heavy password checker.
import http from "k6/http";
import { check, sleep } from "k6";

const BASE = __ENV.BASE_URL;
export const options = {
  insecureSkipTLSVerify: true, // self-signed fallback until the managed cert is ACTIVE
  stages: [
    { duration: "2m", target: 20 },
    { duration: "8m", target: 40 }, // hold: pods 2 -> 6, agents 2 -> 3
    { duration: "2m", target: 0 }, // then watch scale-in
  ],
  thresholds: { http_req_failed: ["rate<0.01"], http_req_duration: ["p(95)<1500"] },
};

export default function () {
  const r = Math.random();
  let res;
  if (r < 0.6) {
    res = http.get(`${BASE}/api/items?limit=20`);
  } else if (r < 0.8) {
    res = http.post(`${BASE}/api/items`, JSON.stringify({ title: `Room ${__VU}-${__ITER}`, description: "seat plan" }), {
      headers: { "Content-Type": "application/json" },
    });
  } else {
    res = http.post(`${BASE}/api/admin/check-password`, JSON.stringify({ password: "ExamSeating2026" }), {
      headers: { "Content-Type": "application/json" },
    });
  }
  check(res, { "2xx": (x) => x.status >= 200 && x.status < 300 });
  sleep(0.2);
}
