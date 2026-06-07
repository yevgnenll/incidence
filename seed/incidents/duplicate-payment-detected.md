---
title: 결제 중복 처리 / 멱등성 키 충돌
service: payment-ledger
alertname: DuplicatePaymentDetected
severity: critical
tags: [payment, idempotency, postgres, ledger, reconciliation]
updated_at: 2026-02-18
---

# 결제 중복 처리 / 멱등성 키 충돌

## 증상
- 동일 `order_id`에 대해 결제 레코드가 2건 이상 INSERT됨
- 애플리케이션 로그에 `org.postgresql.util.PSQLException: ERROR: duplicate key value violates unique constraint "idempotency_key"`
- `DataIntegrityViolationException` 발생 후 500 응답 또는 사용자에게 결제 실패로 노출(실제로는 1건 승인됨)
- 정산 배치에서 PG사 승인액과 원장 합계 불일치 경보(`ledger_mismatch_amount > 0`)

## 영향
- 고객 이중 출금/이중 청구 가능성, CS 문의 급증
- 정산 금액 불일치로 마감 지연, 회계 신뢰도 저하
- PG사 망취소/환불 처리 비용 발생

## 원인 (가설)
- 클라이언트 재시도 또는 게이트웨이 타임아웃 후 네트워크 재전송으로 동일 결제 요청 중복 도착
- 멱등성 키 미적용 또는 키 범위 오류(주문ID만 사용해 정상 재주문과 충돌, 혹은 요청ID만 사용해 멱등 보장 실패)
- 동시 요청 race condition: 두 트랜잭션이 SELECT 후 거의 동시에 INSERT(check-then-act)
- 결제 상태기계가 `APPROVED` 이후 재승인을 차단하지 못함

## 해결 단계
1. **멱등성 키 제약 확인** — `payment` 테이블의 멱등성 키가 `(order_id, request_id)` 조합 유니크 제약(`idempotency_key`)으로 잡혀 있는지 확인. 누락 시 마이그레이션으로 유니크 인덱스 추가하여 DB 레벨에서 중복을 차단.
2. **중복 요청 idempotent 처리** — 유니크 제약 위반(`DataIntegrityViolationException`)을 잡아 실패가 아닌 기존 결제 결과를 조회해 반환하도록 변경. `INSERT ... ON CONFLICT (order_id, request_id) DO NOTHING` 후 기존 레코드 SELECT 패턴 적용.
3. **결제 상태기계 점검** — 상태 전이를 `PENDING -> APPROVED -> SETTLED`로 단방향 고정, `APPROVED` 상태에서 재승인 요청은 차단하고 기존 승인 응답 반환하도록 가드 추가.
4. **중복 레코드 조사 및 정산 보정** — 중복 INSERT가 실제 발생한 구간을 `order_id` 기준으로 조사. 잘못 적재된 금액은 **삭제하지 말고** 반대 부호의 보정(adjustment) 트랜잭션을 원장에 기록해 잔액을 정상화하고 감사 추적을 남긴다.

## 검증
- 동일 `(order_id, request_id)`로 재요청 시 신규 레코드 없이 동일 응답 반환되는지 통합 테스트
- `ledger_mismatch_amount` 경보 해제 및 정산 합계가 PG 승인액과 일치하는지 확인
- 부하 환경에서 동시 중복 요청 보내 race condition 재현 안 되는지 확인

## 예방 / 후속
- 결제 API에 `Idempotency-Key` 헤더 필수화 및 클라이언트 SDK 재시도 정책 표준화
- 멱등성 키 만료/재사용 정책 문서화, 중복 차단 메트릭 대시보드화
- 사후 보정 내역 회계팀 공유 및 재발 방지 회고
