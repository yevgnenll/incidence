---
title: DB 커넥션 풀 고갈
service: order-service
alertname: HikariCPPoolExhaustion
severity: critical
tags: [hikaricp, database, connection-pool, transaction, jdbc]
updated_at: 2026-03-22
---

# DB 커넥션 풀 고갈

## 증상
- 로그에 `HikariPool-1 - Connection is not available, request timed out after 30000ms` 반복 발생
- HikariCP 메트릭에서 `hikaricp_connections_active == hikaricp_connections_max`, `hikaricp_connections_pending`(대기 스레드) 증가
- `/api/v1/orders` 응답 지연 및 타임아웃, 일부 요청 5xx
- DB 세션 모니터에서 idle-in-transaction 또는 장시간 실행 쿼리 관측

## 영향
- 주문 생성/조회 API 전반 지연·실패, 처리량 급감
- 대기 스레드 누적으로 톰캣 워커 포화, 서비스 전체 응답 불가 위험

## 원인 (가설)
- 커넥션 누수: 예외 경로 등에서 커넥션이 풀로 반납되지 않음
- 롱 트랜잭션: `@Transactional` 범위 안에 외부 API 호출/대용량 처리가 포함되어 커넥션 장기 점유
- `maximumPoolSize`가 실제 동시성 대비 부족

## 해결 단계
1. **풀 사이즈·사용량 점검** — `spring.datasource.hikari.maximumPoolSize`와 active/pending 메트릭을 비교해 일시적으로 적정 수준 상향(DB max_connections 한도 내). 무작정 키우지 말고 병목 원인과 병행 분석.
2. **누수 탐지 활성화** — `spring.datasource.hikari.leakDetectionThreshold`(예: 30000ms)를 설정해 미반납 커넥션의 스택트레이스를 로그로 확보하고 누수 지점 특정.
3. **롱/슬로우 트랜잭션 식별** — DB의 활성 세션·슬로우 쿼리 로그와 APM 트레이스로 장시간 트랜잭션을 찾고, `@Transactional` 경계에서 외부 호출을 분리해 트랜잭션 시간을 단축.
4. **커넥션 반납 보장** — JDBC/JPA 사용처를 점검해 try-with-resources 또는 트랜잭션 매니저가 모든 경로에서 close/commit/rollback 되도록 보정.

## 검증
- active 커넥션이 max 미만으로 안정화되고 pending 대기가 0으로 회귀하는지 확인
- `Connection is not available` 로그 소멸 및 주문 API 응답시간 정상화 확인

## 예방 / 후속
- leakDetectionThreshold 상시 적용, 풀 포화/대기 시간 임계 알림 추가
- 트랜잭션 내 외부 I/O 금지 가이드 및 슬로우 트랜잭션 정기 리뷰, 부하 테스트로 풀 사이징 검증
