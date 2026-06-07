---
title: 정산 배치 잡 지연/중단
service: settlement-batch
alertname: SettlementBatchStuck
severity: critical
tags: [batch, quartz, spring-batch, settlement, scheduler]
updated_at: 2026-03-09
---

# 정산 배치 잡 지연/중단

## 증상
- 정산 배치 SLA(예: 마감 06:00) 초과, 잡이 완료되지 않음
- Spring Batch `BATCH_JOB_EXECUTION.STATUS = STARTED`로 장시간 고착, 마지막 step 진행 없음(처리 row 증가 멈춤)
- Quartz 트리거가 `BLOCKED`/`ERROR` 상태, 스레드 덤프상 특정 step 스레드가 외부 호출 또는 락 대기에서 멈춤
- 후속 잡 미실행으로 정산/송금 일괄 지연

## 영향
- 정산 마감 지연으로 가맹점 정산 송금 지연, 자금 흐름 차질
- 다운스트림 회계/리포트 잡 연쇄 지연
- 재실행 시 중복 정산 위험

## 원인 (가설)
- 락 보유: 다른 인스턴스 또는 이전 실행이 비정상 종료되며 `QRTZ_LOCKS` 또는 분산 락을 점유한 채 미해제
- 대량 데이터/외부 의존 지연: 정산 대상 급증, PG·은행 API 응답 지연으로 청크 처리가 블록
- 청크 처리 실패 후 멈춤: skip/retry 한도 초과 또는 트랜잭션 롤백 후 step이 진행하지 못하고 행(hang)
- 커넥션 풀 고갈로 새 트랜잭션 획득 대기

## 해결 단계
1. **잡 실행 상태·락 점검** — `BATCH_JOB_EXECUTION` / `BATCH_STEP_EXECUTION`에서 `STARTED` 잡과 마지막 read/write 카운트를 확인하고, `QRTZ_LOCKS`·`QRTZ_FIRED_TRIGGERS` 또는 분산 락(Redis/DB)에서 점유 주체와 보유 시간을 식별.
2. **좀비 실행 정리·재기동** — 죽은 인스턴스가 남긴 좀비 실행은 `BATCH_JOB_EXECUTION` 상태를 `FAILED`로 보정 처리(레코드 삭제가 아닌 상태 갱신)하고 점유 락을 안전하게 해제한 뒤, 단일 실행 보장(분산 락/`ShedLock`)을 확인하고 재기동.
3. **청크/타임아웃·재시작 설정 조정** — 청크 사이즈를 부하에 맞게 축소, 외부 호출에 connect/read 타임아웃과 retry 한도 설정, 잡을 `restartable=true`로 두어 마지막 커밋 지점부터 재개 가능하도록 구성.
4. **외부 의존 헬스 확인** — PG/은행 API와 DB 커넥션 풀(`HikariCP`) 상태를 확인. 의존성이 죽었으면 정상화 후 재개하고, 풀 고갈 시 `maximumPoolSize`·leak detection 점검.

## 검증
- 재기동 후 step의 read/write 카운트가 정상 증가하고 잡이 `COMPLETED`로 종료되는지 확인
- 재시작 구간이 이전 커밋 지점부터 이어져 중복 정산이 없는지 정산 합계 대조
- 다음 스케줄에 SLA 내 정상 완료되는지 모니터링

## 예방 / 후속
- 잡 실행 시간/지연 메트릭과 락 보유 시간 알림 구성
- `ShedLock` 등으로 다중 인스턴스 중복 실행 원천 차단 및 잡 타임아웃 가드 추가
- 대량 처리 시 파티셔닝/멀티스레드 step 도입 검토 및 외부 호출 회로차단기 적용
