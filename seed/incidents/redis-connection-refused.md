---
title: Redis 연결 거부 / 캐시 장애
service: session-cache
alertname: RedisConnectionRefused
severity: critical
tags: [redis, lettuce, cache, failover, timeout]
updated_at: 2026-02-14
---

# Redis 연결 거부 / 캐시 장애

## 증상
- 애플리케이션 로그에 Lettuce `Unable to connect to Redis` 및 `io.lettuce.core.RedisConnectionException: Connection refused` 반복 발생.
- `spring.data.redis` 호출 구간에서 `RedisCommandTimeoutException: Command timed out after 1 second(s)` 동반.
- 캐시 미스율(`cache.gets{result=miss}`)이 평소 5% → 90%+ 로 급증, 그 부하가 그대로 DB로 전가되어 커넥션풀 포화 및 쿼리 지연 발생.
- Grafana에서 Redis `connected_clients` 0 또는 급락, 헬스체크 `/actuator/health` 의 redis 항목 DOWN.

## 영향
- 세션·인증 토큰 조회가 캐시 대신 DB로 몰리며 로그인/결제 API p99 지연 급증.
- DB 부하 전가로 다른 서비스까지 동반 지연(연쇄 장애) 위험.

## 원인 (가설)
- Redis 인스턴스 다운 또는 Sentinel/Cluster 페일오버 진행 중 마스터 전환 지연.
- 네트워크·방화벽 변경(보안그룹/NACL)으로 6379 포트 차단.
- Lettuce 커넥션풀 고갈 또는 `timeout`/`shutdown-timeout` 설정 부적절로 재연결 실패.
- `maxmemory` 도달 후 eviction 폭주로 응답 불가(`OOM command not allowed`).

## 해결 단계
1. **Redis 헬스·페일오버 상태 확인** — `redis-cli -h <host> ping`, `INFO replication`, Sentinel이면 `SENTINEL master <name>` 로 현재 마스터/슬레이브 역할과 전환 여부 확인. 페일오버 중이면 새 마스터 엔드포인트로 트래픽이 향하는지 점검.
2. **네트워크·보안그룹 점검** — 앱 노드에서 `nc -vz <host> 6379` 로 도달성 확인, 보안그룹/NACL 6379 인바운드 규칙과 최근 변경 이력 검토.
3. **Lettuce 풀/타임아웃/재연결 설정 점검** — `spring.data.redis.lettuce.pool.max-active`, `timeout`, `cluster.refresh.adaptive=true`, `auto-reconnect=true` 확인. 토폴로지 변경 후에도 풀이 옛 노드를 잡고 있지 않은지 확인하고 필요 시 새 풀로 재초기화.
4. **DB 폴백 및 thundering herd 방지** — 캐시 부재 시 DB 폴백 경로가 정상인지 확인하고, 동일 키 동시 재생성이 몰리지 않도록 mutex/단일비행(single-flight) 또는 짧은 TTL 부정 캐시로 재유입을 완충.

## 검증
- `/actuator/health` redis 항목 UP, 캐시 미스율이 평상 수준으로 회복.
- Redis `connected_clients` 정상 범위, 앱 로그에서 `RedisConnectionException` 신규 발생 중단, DB 커넥션풀 사용률 정상화 확인.

## 예방 / 후속
- Sentinel/Cluster 다중화와 페일오버 자동화 점검, 클라이언트 토폴로지 새로고침 주기 검토.
- `maxmemory-policy`와 용량 임계 알람 설정, Lettuce 타임아웃·풀 사이즈를 부하 기준으로 재정의하고 캐시 스탬피드 방어 패턴을 표준화.
