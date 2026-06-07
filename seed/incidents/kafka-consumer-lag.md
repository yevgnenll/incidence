---
title: Kafka consumer lag 급증
service: settlement-consumer
alertname: KafkaConsumerLag
severity: warning
tags: [kafka, consumer, lag, rebalance, dlq]
updated_at: 2026-04-09
---

# Kafka consumer lag 급증

## 증상
- consumer group lag이 지속 누적(`kafka_consumergroup_lag` 우상향)
- 잦은 rebalance 발생, 로그에 `Member ... sending LeaveGroup request ... consumer poll timeout has expired`
- `max.poll.interval.ms` 초과로 broker가 컨슈머를 그룹에서 제외하고 partition 재할당
- 정산 메시지 처리 지연으로 다운스트림 반영 지체

## 영향
- 정산 데이터 반영 지연, 마감/리포트 SLA 위반 위험
- 반복 rebalance로 처리량 저하 및 동일 메시지 재처리 부담 증가

## 원인 (가설)
- 메시지당 처리 로직 병목(외부 호출/DB 쓰기)으로 poll 주기 내 처리 미완료
- 파티션 수와 컨슈머 인스턴스 수 불균형으로 처리 병렬성 부족
- 한 번의 poll 처리 시간이 `max.poll.interval.ms`를 초과

## 해결 단계
1. **파티션·컨슈머 수 점검** — 토픽 파티션 수와 컨슈머 인스턴스 수를 비교해 병렬성을 맞추고, 필요 시 파티션 수 상향 또는 컨슈머 스케일아웃으로 처리 분산.
2. **poll 파라미터 조정** — `max.poll.records`를 낮춰 1회 처리량을 줄이고, 처리 시간이 길면 `max.poll.interval.ms`를 현실적인 값으로 상향해 불필요한 rebalance 방지.
3. **처리 병목 개선** — APM으로 메시지 처리 핫스팟을 프로파일링하고, 외부 호출/DB 쓰기를 배치 처리하거나 비동기화해 건당 처리 시간을 단축.
4. **독성 메시지 격리** — 반복 실패로 진행을 막는 poison message는 재시도 한도 초과 시 DLQ(dead-letter topic)로 분리해 컨슈머 진행을 보장(원본은 보존).

## 검증
- consumer group lag이 감소·정상 범위로 수렴하고 rebalance 빈도가 안정화되는지 확인
- `commit`/처리 성공률 메트릭과 DLQ 유입량이 기대 범위인지 확인

## 예방 / 후속
- 파티션·컨슈머 비율과 poll 파라미터를 표준화하고 lag/리밸런스 알림 임계값 정의
- DLQ 모니터링·재처리 절차 문서화 및 처리 로직 성능 회귀 테스트 추가
