---
title: DB 데드락 / 락 경합
service: wallet-service
alertname: DbDeadlock
severity: warning
tags: [database, deadlock, transaction, jpa]
updated_at: 2026-04-22
---

# DB 데드락 / 락 경합

## 증상
- MySQL 에러 `Deadlock found when trying to get lock; try restarting transaction` (SQLState 40001).
- Spring `CannotAcquireLockException` / `DeadlockLoserDataAccessException` 발생, 트랜잭션 롤백 급증.
- 잔액 갱신 API p99 지연 상승 및 일부 요청 실패, 재시도 트래픽 증가.

## 영향
- 지갑 잔액 갱신/이체 처리 지연 및 일부 실패로 사용자 결제 경험 저하.
- 롤백 누적으로 커넥션 점유 시간 증가, 풀 고갈 위험.

## 원인 (가설)
- 동일 자원(계좌 행)에 대해 트랜잭션마다 상이한 락 획득 순서로 교착.
- 트랜잭션 범위가 넓어(외부 호출 포함) 락 보유 시간이 김.
- 인기 계좌의 핫 로우 경합 — 잔액 컬럼 동시 갱신 집중.

## 해결 단계
1. **충돌 쿼리 식별** — `SHOW ENGINE INNODB STATUS`의 `LATEST DETECTED DEADLOCK` 섹션과 `performance_schema.data_lock_waits`로 충돌한 두 트랜잭션과 인덱스를 특정한다.
2. **락 획득 순서 일관화** — 다중 행 갱신 시 항상 동일 기준(예: `account_id ASC`)으로 정렬해 잠금하도록 코드를 수정, 순환 대기를 제거한다.
3. **트랜잭션 범위 축소** — `@Transactional` 경계 내 외부 API 호출/대기 작업을 분리하고, 조회는 트랜잭션 밖으로 빼 락 보유 시간을 최소화한다.
4. **핫 로우 낙관적 락 + 재시도** — JPA `@Version` 낙관적 락 적용 후 `OptimisticLockException` 시 지수 백오프(jitter 포함) 재시도로 충돌을 흡수한다.

## 검증
- 데드락 발생 카운트(메트릭/로그) 감소 및 롤백률 정상 복귀 확인.
- 잔액 갱신 API p99 지연이 기준선으로 회복되는지 부하 테스트로 검증.

## 예방 / 후속
- 데드락 발생 시 알림 + 충돌 쿼리 자동 수집 대시보드 구성.
- 잔액 집계는 이벤트 소싱/원장(ledger) 누적 방식 검토로 핫 로우 경합 완화.
