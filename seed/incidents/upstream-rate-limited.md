---
title: 외부 API 레이트리밋 초과 (KYC)
service: kyc-gateway
alertname: UpstreamRateLimited
severity: warning
tags: [ratelimit, upstream, kyc, resilience]
updated_at: 2026-05-09
---

# 외부 API 레이트리밋 초과 (KYC)

## 증상
- 외부 KYC 벤더 API에서 `HTTP 429 Too Many Requests` 응답 급증.
- 응답에 `Retry-After: 30` 헤더 수신, Spring `WebClientResponseException$TooManyRequests` 다발.
- 신원 인증(KYC) 처리 지연/실패로 가입·한도상향 플로우 적체.

## 영향
- 신규 가입 및 본인확인 지연으로 전환율 저하, 사용자 이탈 가능.
- 무분별한 재시도로 벤더 한도를 추가 소모해 장애 악화(thundering herd).

## 원인 (가설)
- 마케팅 이벤트 등으로 KYC 호출량 급증, 벤더 분당 한도 초과.
- 클라이언트측 레이트리밋 미구현으로 순간 버스트가 한도를 직격.
- 429에도 즉시·고정 간격 재시도로 재시도 폭주가 상황을 악화.

## 해결 단계
1. **429/Retry-After 존중 백오프** — Resilience4j Retry로 `Retry-After` 헤더 값을 우선 적용하고, 없으면 지수 백오프 + jitter로 재시도하도록 구성한다.
2. **클라이언트측 레이트리미터 도입** — Resilience4j `RateLimiter`(토큰 버킷)로 벤더 한도 이하의 송신율을 강제, 초과분은 큐잉하거나 우아하게 지연시킨다.
3. **호출 배치·캐시로 총량 절감** — 동일인 중복 조회를 단기 캐시로 흡수하고, 벤더가 지원하면 배치 엔드포인트로 묶어 호출 수를 줄인다.
4. **벤더 협의/대체 경로** — 벤더와 한도 상향을 협의하고, 비핵심 검증은 대체 KYC 공급자로 분산하거나 비동기 처리로 전환한다.

## 검증
- 429 응답률이 0에 수렴하고 KYC 성공률/처리시간이 기준선 복귀 확인.
- 송신율 메트릭이 설정한 레이트리밋 상한 이하로 유지되는지 관찰.

## 예방 / 후속
- 벤더별 한도를 설정값으로 외부화하고 한도 대비 사용률 대시보드/경보 구성.
- 트래픽 급증 이벤트 사전 공유 프로세스 수립, 큐 기반 평탄화(load shedding) 검토.
