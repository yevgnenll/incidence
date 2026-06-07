---
title: 슬로우 쿼리 / 인덱스 미사용 풀스캔
service: reporting-service
alertname: SlowQueryFullScan
severity: warning
tags: [database, slow-query, index, mysql, performance]
updated_at: 2026-04-09
---

# 슬로우 쿼리 / 인덱스 미사용 풀스캔

## 증상
- `slow_query_log` 항목 급증, `long_query_time`(예: 1s) 초과 쿼리 다수
- `EXPLAIN` 결과 `type=ALL`(풀스캔), `key=NULL`, `Extra=Using filesort`/`Using temporary`
- 리포팅 API p95 쿼리 시간 급증(수백 ms → 수 초), DB CPU·`Threads_running` 상승
- HikariCP `Connection is not available, request timed out after 30000ms`(커넥션 풀 고갈) 동반 가능

## 영향
- 리포트/정산 집계 화면 응답 지연·타임아웃, 배치 잡 SLA 위반
- DB 부하 전이로 동일 인스턴스의 타 서비스 쿼리 동반 지연

## 원인 (가설)
- WHERE/JOIN 컬럼 인덱스 부재, 또는 컬럼에 함수 적용(`DATE(created_at)=...`)·암묵 형변환(문자열 컬럼에 숫자 바인딩)으로 인덱스 미사용
- 옵티마이저 통계 부정확으로 잘못된 실행계획 선택
- 대량 결과 정렬/그룹핑(`ORDER BY`, `GROUP BY`)에 적합한 인덱스 부재로 filesort 발생

## 해결 단계
1. **슬로우 로그·EXPLAIN 분석** — `pt-query-digest`로 상위 쿼리 식별 후 `EXPLAIN FORMAT=JSON`으로 `type`/`key`/`rows`/`filtered` 확인, 풀스캔·filesort 지점 특정.
2. **적절한 인덱스 추가(additive)** — WHERE+ORDER BY 순서를 고려한 복합 인덱스, SELECT 컬럼 포함 커버링 인덱스 추가. 예: `ALTER TABLE settlement ADD INDEX idx_merchant_created (merchant_id, created_at, amount)`. 운영은 온라인 DDL/`pt-online-schema-change`로 무중단 적용.
3. **쿼리 리라이트로 인덱스 타게** — 컬럼 함수 제거(`created_at >= ? AND created_at < ?`로 범위화), 바인딩 타입 일치로 형변환 제거, 불필요한 `SELECT *` 제거.
4. **통계 갱신·페이지네이션** — `ANALYZE TABLE settlement`로 통계 재계산, OFFSET 기반 대신 keyset(커서) 페이지네이션 적용으로 깊은 페이지 풀스캔 방지.

## 검증
- 동일 쿼리 `EXPLAIN`에서 `type=ref/range`, `key`가 신규 인덱스로 지정, `rows` 대폭 감소 확인
- 슬로우 로그 항목 감소, 리포팅 p95 정상화, DB CPU·`Threads_running` 안정화

## 예방 / 후속
- CI에 슬로우 쿼리/풀스캔 리그레션 체크 추가, `EXPLAIN` 리뷰를 PR 기준에 포함
- 신규 인덱스는 추가만 하고 기존 인덱스·데이터는 삭제하지 않음. 주기적 `pt-query-digest` 리포트로 회귀 모니터링
