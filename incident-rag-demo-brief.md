# 장애대응 RAG 데모 — Claude Code 킥오프 브리프

> 사용법: 이 문서를 새 Claude Code 세션의 첫 메시지로 붙여넣거나, 데모 레포 루트에 `BRIEF.md`(또는 `CLAUDE.md`)로 저장해서 항상 참조하게 한다. 작업은 아래 "단계별 실행" 순서를 따르고, 각 단계 끝에서 멈춰 확인받는다.

---

## 1. 한 줄 요약

모니터링 알림(에러)이 webhook으로 들어오면, 사내 위키/과거 인시던트 지식을 RAG로 검색해 **원인 가설 + 해결 단계 + 출처 링크 + 신뢰도**를 만들어 Slack에 보내는 시스템을, **n8n으로 로컬에서 돌아가는 데모**로 만든다.

## 2. 데모 범위 (Scope)

**범위 안 (이번에 만든다)**
- n8n 두 개 워크플로: ① 지식 인덱싱 ② 알림 조회·응답
- 로컬 벡터 검색(PGVector) + 로컬 임베딩(Ollama)
- 알림 정규화 → 핑거프린트 dedup → (가벼운) PII 마스킹 → top-k 검색 → LLM 합성 → 출력
- 검증 스크립트(수용 기준 4종)

**범위 밖 (이번엔 안 한다 — 프로덕션 과제)**
- 실제 Confluence 연동, 실제 Alertmanager/Matrix 연동
- 사내 LLM 게이트웨이 연동, 강한 PII 스크러빙, 컴플라이언스
- 멀티에이전트, 자동 remediation, 그래프 기반 blast-radius

## 3. 데모 가정 (프로덕션과 다른 점 — 명시적)

| 항목 | 프로덕션 | 데모 |
|---|---|---|
| 지식 소스 | Confluence (REST 증분 동기화) | `seed/incidents/*.md` mock 한국어 문서 |
| 트리거 | Alertmanager/Matrix webhook | `fixtures/sample-alert.json` + curl |
| LLM | 사내 승인 경로 (Claude/로컬) | 기본 로컬 Ollama, 플래그로 Claude API 교체 |
| 임베딩 | 로컬 모델(사내) | 로컬 Ollama `bge-m3` (한국어 다국어) |
| 출력 | Slack (사내 채널) | Slack incoming webhook 있으면 사용, 없으면 콘솔/파일 |

## 4. 타깃 아키텍처 (구체 기술)

- **오케스트레이션**: n8n (Docker self-host)
- **벡터 스토어**: Postgres + `pgvector` (Docker). 컬럼 `vector(1024)` (bge-m3 차원)
- **임베딩**: Ollama `bge-m3` (로컬, 한국어 문서/쿼리)
- **LLM**: 기본 Ollama `qwen2.5`(또는 보유 모델). `LLM_PROVIDER=anthropic`로 Claude API 교체 가능
- **출력**: Slack Incoming Webhook (`SLACK_WEBHOOK_URL` 없으면 콘솔/파일 폴백)

### 워크플로 A — 인덱싱
스케줄/수동 트리거 → `seed/incidents/*.md` 읽기 → Text Splitter(청크 512~1024, 오버랩 64~128) → Ollama 임베딩(bge-m3) → PGVector insert. 청크 메타데이터에 `source_path`, `title`, `updated_at` 포함(나중에 stale 페널티용).

### 워크플로 B — 조회·응답
Webhook 수신 → ① 정규화(alertname·service·message, 숫자/ID 마스킹) → ② 핑거프린트 + dedup(최근 window 내 동일 시그니처면 skip) → ③ 가벼운 PII 마스킹 → ④ 쿼리 임베딩 → ⑤ PGVector top-k → ⑥ LLM 합성(JSON: `root_cause`, `steps`, `sources`, `confidence`) → ⑦ 출력(신뢰도 임계값 미만이면 "관련 문서 없음, 수동 확인" 폴백).

## 5. 수용 기준 (검증 가능 — 이게 "완료"의 정의)

데모는 아래 4개가 통과하면 완료. `scripts/verify.sh`로 자동 검증되게 만든다.

1. **인덱싱**: seed 문서 3개 적재 후 `SELECT count(*) FROM doc_chunks` > 0
2. **조회 정확도**: `PaymentApprovalTimeout` 알림 투입 → 검색 top-1이 결제 타임아웃 문서, `confidence ≥ 임계값`, 출력에 해결 단계 + 출처 경로 포함
3. **dedup**: 동일 알림을 window 내 2회 투입 → 출력은 1회만 (2번째 suppressed)
4. **폴백(환각 방지)**: 매칭 문서 없는 알림(예: `RandomUnknownAlert`) 투입 → "관련 문서 없음" 반환, 없는 해결책을 지어내지 않음

## 6. 단계별 실행 (각 단계 끝에서 멈추고 확인)

**Phase 0 — Investigate**
- Docker, Ollama 설치 확인. `ollama pull bge-m3`, `ollama pull qwen2.5` 가능 여부 확인
- n8n 버전과 사용할 노드(PGVector / Ollama Embeddings / Ollama or Anthropic Chat / Webhook / Code) 존재 확인
- 확인 결과를 보고하고 멈춤

**Phase 1 — Plan**
- 레포 구조(아래 §8)와 docker-compose, 두 워크플로의 노드 구성을 글로 먼저 제시
- 막히는 부분/대안 트레이드오프를 명시하고 멈춰 확인받음

**Phase 2 — Execute (이 순서대로, 한 번에 하나씩)**
1. infra: `docker-compose.yml`(n8n + postgres-pgvector), `db/init.sql`(extension + `doc_chunks` 테이블), `.env.example`
2. `seed/incidents/*.md` 시드 문서 (아래 §7 픽스처 사용)
3. 워크플로 A(인덱싱) JSON → import 후 실행 → 수용 기준 1 확인
4. 워크플로 B(조회) JSON → `fixtures/sample-alert.json`로 실행 → 수용 기준 2~4 확인
5. `scripts/verify.sh` 작성

**Phase 3 — Verify**
- 4개 수용 기준 전부 통과 확인. 실패 시 원인 보고 후 surgical 수정

## 7. 시드 픽스처 (concrete — 그대로 생성)

`seed/incidents/` 한국어 mock 문서 3종(Kotlin/Spring 핀테크 도메인):

- `payment-approval-timeout.md` — 제목 "결제 승인 타임아웃 (PG 응답 지연)". 증상: `SocketTimeoutException`, PG p99 급증. 해결: 서킷브레이커 임계값 점검 → 재시도 백오프 → PG 상태페이지 확인 → 타임아웃 설정 재검토
- `hikaricp-pool-exhaustion.md` — 제목 "DB 커넥션 풀 고갈". 증상: `Connection is not available, request timed out`. 해결: `maximumPoolSize` 점검 → leak detection 활성화 → 슬로우 쿼리/롱 트랜잭션 확인
- `kafka-consumer-lag.md` — 제목 "Kafka consumer lag 급증". 증상: lag 누적, rebalance 반복. 해결: 파티션/컨슈머 수 점검 → `max.poll.records`/`max.poll.interval.ms` 조정 → 처리 병목 프로파일

`fixtures/sample-alert.json` (Alertmanager 형식):
```json
{
  "status": "firing",
  "labels": { "alertname": "PaymentApprovalTimeout", "service": "payment-approval", "severity": "critical" },
  "annotations": { "summary": "결제 승인 응답 지연", "description": "PG 응답 p99 8s, SocketTimeoutException 다수 발생" },
  "startsAt": "2026-06-07T10:00:00Z"
}
```

정규화/핑거프린트 규칙:
- 정규화 메시지 = `description`에서 숫자·UUID·거래ID 마스킹(`8s`→`<N>s`, `\b[0-9a-f-]{16,}\b`→`<ID>`)
- 핑거프린트 = `sha1(service + ":" + alertname + ":" + normalized_message)`
- dedup window = 10분 (데모 검증 편의상 환경변수로 조정 가능)

## 8. 레포 구조 (제안)

```
incident-rag-demo/
  docker-compose.yml
  .env.example
  db/init.sql
  seed/incidents/*.md
  n8n/workflows/indexing.json
  n8n/workflows/query.json
  fixtures/sample-alert.json
  scripts/verify.sh
  README.md
```

## 9. 제약 / 규칙

- **삭제 금지**: DB drop, 파일/레코드 삭제 금지. 스키마 변경은 additive 마이그레이션만
- **Surgical**: 작업과 무관한 코드/파일 건드리지 않음. 한 번에 하나의 워크플로
- **확인 후 진행**: 큰 구조 변경(스키마, 워크플로 분리 방식) 전엔 plan 제시하고 멈춤
- **비밀키**: `.env`는 `.gitignore`. 실제 키/웹훅 URL을 코드/JSON에 하드코딩하지 않음
- **출처 강제**: LLM 프롬프트는 검색된 컨텍스트에만 근거하고, 근거 없으면 "모른다"고 답하게 한다(환각 금지)

## 10. 프로덕션 전환 시 열린 결정 (데모 비차단 — 메모만)

- 사내 승인 LLM 게이트웨이 유무 → 있으면 OpenAI 호환 엔드포인트/Anthropic 노드로 교체
- raw 에러의 PII/거래정보 실재 여부 → PII 스크러빙 강도(차단 vs 마스킹) 결정
- 실제 Confluence 증분 동기화(lastModified) + stale 문서 검색 페널티/재랭킹
- 해결된 인시던트 resolution을 incident DB로 적재하는 자가 큐레이션 루프(Confluence와 하이브리드)
- Alertmanager의 grouping/inhibition을 1차 필터로 활용

## 11. 출발점 레퍼런스

- n8n 템플릿 "Analyze failed workflows with Claude" (#12502): 에러 시그니처 dedup + 신뢰도 점수 + 알림 피로 방지 패턴. 저장소를 PGVector로 바꾸면 본 데모에 근접
- Aurora (Arvo AI, 오픈소스): webhook → 벡터 검색(런북/과거 인시던트) → RCA 합성 흐름의 코드 레벨 참고
- Meta RCA(공개): 2단계(검색으로 후보 축소 → LLM 랭커) + 낮은 신뢰도 억제 — §5의 폴백 기준 근거
