---
title: GC Stop-The-World 지연 급증
service: ledger-service
alertname: GcPauseSpike
severity: warning
tags: [gc, jvm, latency, g1, profiling]
updated_at: 2026-04-09
---

# GC Stop-The-World 지연 급증

## 증상
- GC 로그에 Full GC Stop-The-World가 수초 단위로 기록(`Pause Full (G1 Evacuation Pause) ... 3200ms`), 해당 구간 동안 요청 처리 멈춤.
- API p99 응답 지연이 평소 대비 수십 배로 튀고(요청 처리 정지), 일시적 타임아웃 동반.
- GC 로그에 Old Gen 회수가 잦아지고(`Pause Young (Concurrent Start)`/Mixed GC 빈발), Old 점유율이 회수 직후에도 높게 유지.
- `jvm_gc_pause_seconds_max` 와 GC 빈도 지표 동시 상승.

## 영향
- 원장 기록/정산 처리량이 일시 정체되어 후속 배치·정산 마감 지연.
- STW 동안 헬스체크 지연으로 불필요한 인스턴스 재기동·트래픽 재분배 유발 가능.

## 원인 (가설)
- 힙 압박 및 거대 객체(humongous) 할당으로 Old Gen 빠르게 채워져 Full GC 유발.
- 부적절한 GC 알고리즘 선택·힙 사이징(Young/Old 비율, region size, MaxGCPauseMillis 미설정).
- 메모리 누수 초기 단계로 회수 후에도 점유가 누적되는 추세.

## 해결 단계
1. **GC 로그·지표 분석** — `-Xlog:gc*:file=gc.log:time,uptime,level,tags` 로 수집한 로그를 GCViewer/GCeasy로 분석해 pause time 분포, 빈도, humongous 할당, 회수율 확인. STW의 트리거(할당 폭주 vs 누수)를 구분.
2. **GC 선택·힙 사이징 재조정** — 워크로드에 맞춰 G1(`-XX:MaxGCPauseMillis`, `-XX:G1HeapRegionSize`) 튜닝 또는 저지연 요구 시 ZGC(`-XX:+UseZGC`)로 전환. 힙 크기와 Young 비율을 할당률 기준으로 재설정.
3. **할당률 높은 코드 프로파일** — async-profiler(`alloc` 모드) 또는 JFR로 할당 핫스팟을 식별, 불필요한 객체 생성(반복 박싱, 대용량 임시 컬렉션, 거대 바이트 배열)을 재사용/스트리밍으로 줄여 할당 압박 완화.
4. **누수 여부 점검** — 장시간 관측 시 GC 후 Old 점유가 단조 증가하면 힙덤프를 떠 MAT로 누적 객체를 확인하고 캐시·리스너 등록 해제를 점검.

## 검증
- Full GC STW가 목표 SLO(예: pause < 200ms) 이내로 수렴, p99 응답 지연 정상화.
- GC 후 Old Gen 점유가 안정적으로 회수되며 우상향 추세가 사라졌는지 확인.

## 예방 / 후속
- GC pause/빈도·할당률 대시보드와 임계 알람 상시화, 릴리스 전 부하·할당 프로파일 회귀 점검.
- GC 파라미터를 코드/설정으로 버전 관리하고 변경 영향 검증 절차를 표준화.
