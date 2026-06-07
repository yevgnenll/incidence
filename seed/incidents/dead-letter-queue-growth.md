---
title: 데드레터 큐(DLQ) 적체
service: notification-worker
alertname: DeadLetterQueueGrowth
severity: warning
tags: [dlq, kafka, messaging, retry, idempotency]
updated_at: 2026-05-21
---

# 데드레터 큐(DLQ) 적체

## 증상
- DLQ 메시지 수 지속 증가(예: `notification.DLT` lag/메시지 카운트 우상향)
- 동일 메시지 처리 실패 반복, 컨슈머 로그에 `ListenerExecutionFailedException`, `RecordDeserializationException`(역직렬화 실패) 반복
- 다운스트림(SMS/푸시/이메일 게이트웨이) 에러율 상승, `consumer lag` 증가

## 영향
- 알림 발송 지연·누락(인증 OTP, 결제 알림 등 시간 민감 메시지 영향)
- DLQ 적체로 운영 가시성 저하 및 재처리 백로그 누적

## 원인 (가설)
- 포이즌 메시지: 프로듀서/컨슈머 스키마 불일치, Avro/JSON 계약 변경으로 역직렬화 실패
- 다운스트림 게이트웨이 일시 장애(타임아웃/5xx/레이트리밋)로 처리 실패가 DLQ로 적재
- 재시도/백오프 정책 부재 또는 부적절(즉시 DLQ 이동, 무한 재시도 등)

## 해결 단계
1. **DLQ 샘플 점검·원인 분류** — `kafka-console-consumer --topic notification.DLT --property print.headers=true`로 `kafka_dlt-exception-fqcn`/`kafka_dlt-exception-message` 헤더 확인, 역직렬화 실패(스키마)와 다운스트림 실패를 분류.
2. **다운스트림 상태 확인·복구** — 게이트웨이 헬스/레이트리밋·서킷브레이커(Resilience4j) 상태 점검, 장애 복구 또는 폴백 채널 전환.
3. **멱등성 보장하에 재처리(replay)** — `messageId` 기준 dedup 키로 중복 발송 방지 후, 일시 장애가 원인인 메시지를 원본 토픽으로 재전송(replay). DLQ 메시지는 보존하며 파괴적 삭제·purge 금지.
4. **스키마 검증·재시도/백오프 정책 정비** — Schema Registry 호환성(BACKWARD) 강제, `DefaultErrorHandler` + `ExponentialBackOff`(예: 초기 1s, 배수 2, 최대 5회) 적용 후 DLQ 이동. 포이즌 메시지는 재시도 제외(non-retryable) 분류.

## 검증
- 재처리 후 DLQ 카운트 감소·정체 확인, 다운스트림 에러율·consumer lag 정상화
- 멱등성으로 중복 알림 미발생(발송 로그/수신 측 dedup) 확인

## 예방 / 후속
- 스키마 변경 시 호환성 게이트를 CI에 추가, 컨슈머에 멱등 처리 표준화
- DLQ 증가율 경보(증가 추세·임계치) 및 재시도/백오프 표준 라이브러리화로 재발 방지
