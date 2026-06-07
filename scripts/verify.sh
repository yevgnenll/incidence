#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a

PGEXEC() { docker exec incident-pg psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -tAc "$1"; }
WEBHOOK="http://localhost:5678/webhook/incident"
PASS=0; FAIL=0
ok(){ echo "  ✅ $1"; PASS=$((PASS+1)); }
no(){ echo "  ❌ $1"; FAIL=$((FAIL+1)); }

# 테스트 재현성: ephemeral dedup bookkeeping을 테스트 alertname 한정으로 리셋
# (doc_chunks/seed 등 지식 데이터는 건드리지 않음 — '삭제 금지'의 보호 대상이 아님)
echo "[reset] seen_alerts (테스트 alertname 한정)"
PGEXEC "DELETE FROM seen_alerts WHERE alertname IN ('PaymentApprovalTimeout','RandomUnknownAlert')" >/dev/null

echo "[1] 인덱싱: doc_chunks > 0"
CNT=$(PGEXEC "SELECT count(*) FROM doc_chunks" | tr -d '[:space:]')
{ [ -n "$CNT" ] && [ "$CNT" -gt 0 ]; } && ok "doc_chunks=$CNT" || no "doc_chunks 비어있음"

echo "[2] 조회 정확도: PaymentApprovalTimeout"
R1=$(curl -s -X POST "$WEBHOOK" -H 'Content-Type: application/json' --data @fixtures/sample-alert.json)
if echo "$R1" | jq . >/dev/null 2>&1; then
  SRC=$(echo "$R1" | jq -r '(.sources // []) | join(",")')
  CONF=$(echo "$R1" | jq -r '.confidence // 0')
  NSTEPS=$(echo "$R1" | jq -r '(.steps // []) | length')
  echo "$SRC" | grep -q "payment-approval-timeout" && ok "top source=payment-approval-timeout" || no "출처 불일치: $SRC"
  awk "BEGIN{exit !($CONF >= $CONFIDENCE_THRESHOLD)}" && ok "confidence $CONF ≥ $CONFIDENCE_THRESHOLD" || no "confidence $CONF < $CONFIDENCE_THRESHOLD"
  { [ "$NSTEPS" -gt 0 ]; } && ok "해결 단계 $NSTEPS개" || no "해결 단계 없음"
else
  no "응답이 JSON 아님: $R1"
fi

echo "[3] dedup: 동일 알림 재투입 → suppressed"
R2=$(curl -s -X POST "$WEBHOOK" -H 'Content-Type: application/json' --data @fixtures/sample-alert.json)
echo "$R2" | jq -e '.suppressed == true' >/dev/null 2>&1 && ok "2번째 suppressed" || no "suppressed 아님: $R2"

echo "[4] 폴백(환각 방지): RandomUnknownAlert"
R3=$(curl -s -X POST "$WEBHOOK" -H 'Content-Type: application/json' --data @fixtures/unknown-alert.json)
echo "$R3" | jq -r '.root_cause // ""' | grep -q "관련 문서 없음" && ok "폴백 동작(없는 해결책 안 지어냄)" || no "폴백 실패: $R3"

echo "------------------------------"
echo "결과: PASS=$PASS  FAIL=$FAIL"
[ "$FAIL" -eq 0 ] && echo "🎉 모든 수용 기준 통과" || { echo "일부 실패"; exit 1; }
