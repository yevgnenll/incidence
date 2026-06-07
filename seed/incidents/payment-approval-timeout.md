---
title: 결제 승인 타임아웃 (PG 응답 지연)
service: payment-approval
alertname: PaymentApprovalTimeout
severity: critical
tags: [payment, pg, timeout, resilience4j, circuitbreaker]
updated_at: 2026-02-14
---

# 결제 승인 타임아웃 (PG 응답 지연)

## 증상
- 애플리케이션 로그에 `java.net.SocketTimeoutException: Read timed out` 다수 발생 (WebClient/RestTemplate 호출 지점)
- PG(결제대행사) 승인 호출 응답 시간 p99가 평소 300ms에서 8s+ 로 급증
- `POST /api/v1/payments/approve` 5xx 비율 상승, 사용자 결제 실패 알림 증가
- Resilience4j `circuitbreaker_state` 메트릭이 CLOSED 유지된 채 slow call 누적

## 영향
- 결제 승인 실패로 주문 완료 불가, 매출 직접 손실 및 고객 이탈
- 커넥션 장시간 점유로 connection pool 압박, 정상 PG 트랜잭션까지 동반 지연

## 원인 (가설)
- PG 측 응답 지연으로 HTTP 커넥션이 read 타임아웃까지 장시간 점유됨
- Resilience4j 서킷브레이커 임계값(`failureRateThreshold`, `slowCallDurationThreshold`)이 느슨해 차단이 늦게 동작
- connect/read 타임아웃 값이 SLA 대비 과도하게 커서 빠른 실패(fail-fast)가 안 됨

## 해결 단계
1. **서킷브레이커 임계값 점검·강화** — `resilience4j.circuitbreaker.instances.pg.slowCallDurationThreshold`를 PG SLA(예: 2s)에 맞추고 `slowCallRateThreshold`/`failureRateThreshold`를 낮춰 빠르게 OPEN 되도록 조정.
2. **재시도 정책 정비** — `resilience4j.retry`에 지수 백오프(`exponentialBackoffMultiplier`)와 `maxAttempts` 제한을 두어 무분별한 재시도로 인한 부하 증폭 방지. 멱등성 키 기반으로만 재시도.
3. **PG 상태 확인·대체 라우팅 검토** — PG 상태페이지/장애공지 확인 후, 이중화된 보조 PG로의 라우팅 전환 가능 여부 검토 및 일부 트래픽 전환.
4. **타임아웃 단축** — WebClient `responseTimeout`과 connect 타임아웃을 SLA 기준으로 단축해 점유 시간을 줄이고 fail-fast 유도.

## 검증
- p99 응답시간이 정상 범위로 회귀, `SocketTimeoutException` 발생률 0에 수렴 확인
- 결제 승인 API 5xx 비율 및 서킷브레이커 상태 메트릭 정상화 확인

## 예방 / 후속
- PG SLA 기반 타임아웃/서킷 임계값을 표준 프로파일로 코드화하고 부하·카오스 테스트로 검증
- 보조 PG 자동 페일오버 및 PG별 헬스체크/지연 대시보드, 알림 임계값 사전 정의
