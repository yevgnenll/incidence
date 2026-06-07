---
title: JVM 힙 부족 / OOMKilled
service: risk-engine
alertname: JvmHeapOOM
severity: critical
tags: [jvm, heap, oom, memory-leak, kubernetes]
updated_at: 2026-03-22
---

# JVM 힙 부족 / OOMKilled

## 증상
- 애플리케이션 로그에 `java.lang.OutOfMemoryError: Java heap space` 발생 후 스레드 중단.
- 컨테이너가 `OOMKilled` 로 종료(`kubectl describe pod` 의 Last State reason=OOMKilled, exit code 137), 짧은 주기로 재시작 반복(CrashLoopBackOff 직전).
- GC 빈번화: GC 로그에 Full GC 연속 발생, 회수 후에도 Old Gen 점유율이 거의 떨어지지 않음(`after GC` 사용량 고착).
- `container_memory_working_set_bytes` 가 limit에 근접하며 우상향.

## 영향
- 리스크 평가 요청이 OOM·재시작으로 유실/지연되어 거래 승인 판단이 멈추거나 큐 적체 발생.
- 잦은 재시작으로 워밍업 미완 상태 응답 지연 및 다운스트림 타임아웃 유발.

## 원인 (가설)
- 메모리 누수: 무한 증가하는 인메모리 캐시(만료 없는 `Map`/`ConcurrentHashMap`) 또는 이벤트 리스너·스레드풀 누적.
- 컨테이너 메모리 limit과 `-Xmx`(및 메타스페이스/다이렉트버퍼) 미스매치로 힙 외 영역까지 합산 시 limit 초과.
- 대량 데이터 일괄 적재(전체 행을 리스트로 로드)로 순간 힙 급증.

## 해결 단계
1. **힙덤프 수집·분석** — `-XX:+HeapDumpOnOutOfMemoryError -XX:HeapDumpPath=/dumps` 활성화 후 재현 덤프를 확보하거나, 살아있는 인스턴스에서 `jmap -dump:live,format=b,file=heap.hprof <pid>` 수집. Eclipse MAT의 Dominator Tree/Leak Suspects로 점유 상위 객체 식별.
2. **컨테이너 limit vs -Xmx 정합화** — `-XX:MaxRAMPercentage` 또는 명시적 `-Xmx` 를 컨테이너 memory limit 기준으로 재계산(메타스페이스·스택·다이렉트버퍼 여유 확보), limit과 request 재조정.
3. **의심 캐시 크기 제한** — 무한 증가 캐시를 Caffeine `maximumSize`/`expireAfterWrite` 기반 eviction으로 전환하거나, 보조 캐시는 `WeakReference`/`SoftReference` 적용. 리스너·스케줄러 등록/해제 누락 여부 점검.
4. **대량 로드 스트리밍화** — 전체 적재 대신 JDBC `fetchSize`/커서·페이지 처리 또는 리액티브 스트리밍으로 변경해 순간 점유를 분산.

## 검증
- 부하·배치 재현 시 Old Gen 사용량이 GC 후 정상 회수되고 우상향 추세 사라짐.
- `OutOfMemoryError`/OOMKilled 재발 없음, working set이 limit 대비 안정적 여유 유지, 재시작 카운트 증가 멈춤 확인.

## 예방 / 후속
- 힙·GC 지표와 메모리 누수 추세 알람 상시화, 부하 테스트에 장시간 soak 테스트 추가.
- 캐시 정책(상한·만료) 코드 리뷰 기준화 및 대량 처리 경로의 스트리밍/페이징 가이드 문서화.
