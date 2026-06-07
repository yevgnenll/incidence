---
title: 디스크 사용률 임계 초과
service: log-aggregator
alertname: DiskSpaceCritical
severity: critical
tags: [disk, logging, infra, jvm]
updated_at: 2026-03-14
---

# 디스크 사용률 임계 초과

## 증상
- 디스크 사용률 95%+ 도달, `df -h`에서 마운트 포인트 `Use%` 95~100%.
- 애플리케이션 로그에 `java.io.IOException: No space left on device` 다발.
- Logback `RollingFileAppender`가 `Failed to write to file` 출력 후 쓰기 중단.
- 힙덤프(`java_pid*.hprof`) 및 코어덤프 생성 실패 또는 부분 파일 잔존.

## 영향
- 로그 수집/적재 중단으로 관측성 손실, 후속 장애 진단 불가.
- 디스크 기반 임시버퍼 사용 컴포넌트(예: Kafka spool, 업로드 temp) 쓰기 실패.
- 동일 볼륨을 쓰는 다른 프로세스 연쇄 오류 가능.

## 원인 (가설)
- 로그 로테이션 미설정 또는 `maxHistory`/`totalSizeCap` 누락으로 무한 적체.
- `-XX:+HeapDumpOnOutOfMemoryError`로 생성된 힙덤프가 정리되지 않고 누적.
- 코어덤프(`/var/crash`, `core.*`) 누적 또는 `tmp` 임시파일 적체.

## 해결 단계
1. **큰 파일 식별** — `du -sh /var/log/* /tmp/* 2>/dev/null | sort -rh | head -20` 와 `du -h --max-depth=1 / | sort -rh`로 적체 위치를 특정한다.
2. **회전된 오래된 로그·덤프만 보존정책에 따라 정리** — 운영 데이터가 아닌 회전 완료 로그(`*.log.1`, `*.gz`)와 과거 힙덤프/코어덤프만 보존기간 초과분에 한해 신중히 정리한다. 활성 로그/운영 데이터는 절대 건드리지 않는다.
3. **로테이션·보존정책 설정** — Logback에 `SizeAndTimeBasedRollingPolicy` + `maxHistory`/`totalSizeCap` 적용, OS `logrotate`로 컨테이너 외부 로그도 회전 보존하도록 구성한다.
4. **디스크 증설·경보 임계 재설정** — 볼륨 확장 후 경보를 80%(warning)/90%(critical) 다단계로 재설정해 조기 감지한다.

## 검증
- `df -h` 사용률이 안정 임계(80% 미만) 복귀, 애플리케이션 쓰기 에러 소멸 확인.
- 신규 로그 파일이 정상 회전(`*.gz` 생성)되는지 1주기 관찰.

## 예방 / 후속
- 힙덤프 출력 경로를 별도 볼륨으로 분리하고 자동 보존정책 적용.
- 디스크 증가율 기반 예측 경보(추세) 추가, 용량 리뷰 정례화.
