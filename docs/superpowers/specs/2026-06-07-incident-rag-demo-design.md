# 장애대응 RAG 데모 — 설계 문서

> 상태: **승인 대기 (검토 요청)** · 작성일 2026-06-07
> 원본 브리프: `incident-rag-demo-brief.md`

## 1. 목표 (한 줄)

모니터링 알림(에러)이 webhook으로 들어오면, 사내 위키/과거 인시던트 지식을 RAG로 검색해 **원인 가설 + 해결 단계 + 출처 링크 + 신뢰도**를 만들어 Slack에 보내는 시스템을, **n8n으로 로컬에서 돌아가는 데모**로 만든다.

## 2. 스코프

**범위 안**
- n8n 워크플로 2개: ① 지식 인덱싱 ② 알림 조회·응답
- 로컬 벡터 검색(PGVector) + 원격 임베딩/LLM(Ollama @ Tailscale)
- 알림 정규화 → 핑거프린트 dedup → 가벼운 PII 마스킹 → top-k 검색 → LLM 합성 → 출력
- 검증 스크립트(수용 기준 4종)

**범위 밖 (프로덕션 과제 — 안 함)**
- 실제 Confluence/Alertmanager 연동, 사내 LLM 게이트웨이, 강한 PII 스크러빙
- 멀티에이전트, 자동 remediation, 그래프 blast-radius

## 3. 데모 가정 (프로덕션과 다른 점)

| 항목 | 프로덕션 | 데모 |
|---|---|---|
| 지식 소스 | Confluence 증분 동기화 | `seed/incidents/*.md` mock 한국어 문서 **15종**(도메인 비중복) |
| 트리거 | Alertmanager webhook | `fixtures/sample-alert.json` + curl |
| LLM | 사내 승인 경로 | Ollama `gemma4:26b` (원격 Tailscale) |
| 임베딩 | 사내 로컬 모델 | Ollama `bge-m3` (1024차원, 한국어 다국어) |
| 출력 | Slack 사내 채널 | Slack Incoming Webhook (기본), env로 telegram/console 교체 |

> **코퍼스 확정(2026-06-08)**: 인시던트 런북 **15종** 생성 완료(`seed/incidents/`). alertname/service/증상 시그니처가 서로 겹치지 않게 도메인 분산(외부의존·DB·메시징·캐시·JVM/메모리·인프라·도메인로직). 문서 구조 = frontmatter(`title/service/alertname/severity/tags/updated_at`) + `증상/영향/원인(가설)/해결 단계/검증/예방`. → 알림 1건당 top-1 문서가 명확히 하나로 잡힘.
>
> **PDF 책 코퍼스는 보조용으로 검토했으나 폐기**(추후 필요 시 보조 코퍼스로 추가). 사유: PDF 추출 노이즈, 청킹의 의미 무시, "책은 런북이 아님"(실행 단계 부재), ground-truth 부재로 검증 곤란, 수천 청크 재임베딩 비용.

## 4. 확정된 스택 (구체 엔드포인트)

| 구성 | 선택 | 비고 |
|---|---|---|
| 오케스트레이션 | **n8n** `n8nio/n8n:1.74.1` (Docker) | LangChain 노드 번들 포함. Phase 0에서 tag 확정 |
| 벡터 스토어 | **Postgres + pgvector** `pgvector/pgvector:pg16` (Docker) | 벡터 스토어 + dedup 상태 전용 |
| 임베딩 | **Ollama `bge-m3`** | 텍스트 → `vector(1024)` |
| LLM | **Ollama `gemma4:26b`** | 환각 금지/JSON 규칙은 n8n 프롬프트에 (모델 Modelfile 아님) |
| Ollama 엔드포인트 | `http://100.127.31.87:11434` | Mac mini의 Tailscale IP — MagicDNS 의존성 제거 |
| 출력 | Slack Webhook (기본) | `OUTPUT_CHANNEL=slack\|telegram\|console` |

- **n8n 자체 메타DB는 sqlite**(볼륨 영속). Postgres는 벡터/dedup 전용으로 분리 (선택지 A — 데모 단순함 우선).

## 5. 아키텍처 — 두 워크플로

### 워크플로 A — 인덱싱
```
[Manual Trigger]
  → [Read Files]  /data/seed/incidents/*.md  (compose가 ./seed를 ro 마운트)
  → [Code] 메타 부착: source_path, title(첫 헤딩), updated_at(파일 mtime)
  → [PGVector Store · Insert]  table=doc_chunks
       ├ sub: [Text Splitter]  chunk 768 / overlap 96
       └ sub: [Embeddings Ollama · bge-m3]  base=OLLAMA_BASE_URL
```
- 노드 부재 시 폴백: HTTP Request(`/api/embeddings`) + Postgres INSERT 수동 구성.

### 워크플로 B — 조회·응답
```
[Webhook]  POST /webhook/incident   (Alertmanager JSON 수신)
 → [Code] 정규화: alertname·service·description 추출 + 마스킹
          (예: 8s→<N>s,  \b[0-9a-f-]{16,}\b→<ID>)
 → [Code] 핑거프린트 = sha1(service ":" alertname ":" normalized_msg)
 → [Postgres] dedup 조회: seen_alerts 에 window 내 동일 fp 존재?
 → [IF] 중복 → "suppressed" 기록 후 종료              # 수용기준 3
 → [Code] 가벼운 PII 마스킹 (이메일 등)
 → [Embeddings Ollama · bge-m3]  쿼리 임베딩
 → [PGVector Store · Query]  top-k=TOP_K (유사도 점수 포함)
 → [Code] confidence = top-1 유사도 → context 블록 구성
 → [IF] confidence < CONFIDENCE_THRESHOLD
          → "관련 문서 없음, 수동 확인" 출력 (LLM 호출 안 함)  # 수용기준 4
 → [Ollama Chat · gemma4:26b]
          system = 환각금지 + JSON 강제 규칙
          user   = 알림 + <context> 청크
 → [Code] JSON 검증 {root_cause, steps, sources, confidence}
 → [HTTP Request] 출력: Slack Webhook 전송 (+ /data/out 파일 저장)  # 수용기준 2
```

## 6. 데이터 모델 (`db/init.sql`, additive only)

```sql
CREATE EXTENSION IF NOT EXISTS vector;

-- 벡터 스토어 (n8n PGVector 노드 호환 스키마, 테이블명 doc_chunks)
CREATE TABLE IF NOT EXISTS doc_chunks (
  id        bigserial PRIMARY KEY,
  text      text NOT NULL,
  metadata  jsonb,                 -- source_path, title, updated_at 보관
  embedding vector(1024)           -- bge-m3 차원
);
CREATE INDEX IF NOT EXISTS doc_chunks_embedding_idx
  ON doc_chunks USING ivfflat (embedding vector_cosine_ops);

-- dedup 상태 (additive, 삭제 없음)
CREATE TABLE IF NOT EXISTS seen_alerts (
  fingerprint text PRIMARY KEY,
  alertname   text,
  service     text,
  seen_at     timestamptz DEFAULT now()
);
```
- 검증 쿼리 `SELECT count(*) FROM doc_chunks` 그대로 동작.
- `source_path/title/updated_at`은 `metadata` jsonb에 저장 → 출력의 출처 경로로 사용.

## 7. 정규화 / 핑거프린트 / dedup 규칙

- 정규화 메시지 = `description`에서 숫자·단위·ID 마스킹 (`8s`→`<N>s`, `\b[0-9a-f-]{16,}\b`→`<ID>`)
- 핑거프린트 = `sha1(service + ":" + alertname + ":" + normalized_message)`
- dedup window = `DEDUP_WINDOW_MIN`(기본 10분). 동일 fp가 window 내 존재하면 suppress, 아니면 `seen_alerts` INSERT 후 진행.

## 8. 출력 채널 설계

- `OUTPUT_CHANNEL` 환경변수로 분기 — n8n에선 어느 쪽이든 **HTTP Request 노드 1개**라 구현 복잡도 동일.
  - `slack` (기본): `SLACK_WEBHOOK_URL` 로 `{"text": ...}` POST
  - `telegram`: `TELEGRAM_BOT_TOKEN` + `TELEGRAM_CHAT_ID` 로 sendMessage
  - `console`: `/data/out/*.json` 파일 저장 (비밀값 없을 때 폴백)
- 비밀값은 `.env`에만, `.gitignore` 처리. JSON/코드에 하드코딩 금지.

## 9. 수용 기준 (완료의 정의) → 메커니즘 매핑

| # | 기준 | 보장 메커니즘 |
|---|---|---|
| 1 | 인덱싱: 적재 후 `count(*) FROM doc_chunks > 0` | 워크플로 A Insert |
| 2 | `PaymentApprovalTimeout` → top-1이 결제 타임아웃 문서, confidence ≥ 임계값, 해결단계+출처 포함 | 워크플로 B 검색+합성 |
| 3 | 동일 알림 window 내 2회 → 1회만 출력 | `seen_alerts` dedup + IF 분기 |
| 4 | 매칭 없는 알림(`RandomUnknownAlert`) → "관련 문서 없음", 환각 없음 | confidence 임계값 게이트 + 프롬프트 grounding |

- `scripts/verify.sh` 가 4종 자동 검증.

## 10. 환경변수 (`.env.example`)

```
OLLAMA_BASE_URL=http://100.127.31.87:11434
EMBED_MODEL=bge-m3
LLM_PROVIDER=ollama            # anthropic 으로 교체 가능
LLM_MODEL=gemma4:26b
POSTGRES_USER=incident
POSTGRES_PASSWORD=change-me
POSTGRES_DB=incident
PGVECTOR_TABLE=doc_chunks
OUTPUT_CHANNEL=slack           # slack | telegram | console
SLACK_WEBHOOK_URL=
TELEGRAM_BOT_TOKEN=
TELEGRAM_CHAT_ID=
CONFIDENCE_THRESHOLD=0.5
DEDUP_WINDOW_MIN=10
TOP_K=4
```

## 11. 레포 구조

```
incident-rag-demo/
  docker-compose.yml
  .env.example
  .gitignore
  db/init.sql
  seed/incidents/*.md                      # 인시던트 런북 15종 (도메인 비중복) — 생성 완료
  n8n/workflows/indexing.json
  n8n/workflows/query.json
  fixtures/sample-alert.json
  scripts/verify.sh
  README.md
```

## 12. 리스크 & 완화

1. **Docker → Tailscale Ollama 도달성**: 컨테이너는 tailnet에 없음 → **Tailscale IP `100.127.31.87` 직접 사용**(MagicDNS 회피). Phase 0에서 컨테이너 내부 `curl http://100.127.31.87:11434/api/tags` 로 검증. 실패 시 폴백: 호스트 라우팅 점검 / 서브넷 라우팅.
2. **n8n 노드 버전**: PGVector/Ollama/LangChain 노드 존재를 Phase 0에서 확인. 없으면 HTTP+SQL 수동 노드로 폴백.
3. **n8n 파일 접근 제한**: `N8N_RESTRICT_FILE_ACCESS_TO=/data` 등으로 seed 읽기 허용 필요할 수 있음.
4. **confidence 임계값 보정**: 기준 2(통과)·4(폴백) 동시 만족하도록 Phase 3에서 `CONFIDENCE_THRESHOLD` 튜닝.
5. **Slack Incoming Webhook URL**: Claude Code Slack 앱과 별개 — Phase 2에서 발급해 `.env`에 주입.

## 13. 제약 / 규칙 (브리프 §9)

- **삭제 금지**: DB drop·파일 삭제 금지. 스키마 변경은 additive 마이그레이션만.
- **Surgical**: 무관한 코드 건드리지 않음. 한 번에 하나의 워크플로.
- **확인 후 진행**: 큰 구조 변경 전 plan 제시·정지.
- **비밀키**: `.env`는 `.gitignore`. 실제 키/URL 하드코딩 금지.
- **출처 강제**: LLM은 검색된 컨텍스트에만 근거, 근거 없으면 "모른다"(환각 금지).

## 14. 단계별 실행

- **Phase 0 — Investigate**: Docker/Ollama 도달성 확인, n8n 노드 존재 확인, 임베딩/LLM 모델 확인 → 보고 후 정지.
- **Phase 1 — Plan**: 구현 계획(writing-plans)으로 상세화.
- **Phase 2 — Execute (하나씩)**: ① infra(compose/init.sql/.env) → ② seed 문서 → ③ 워크플로 A → 기준1 → ④ 워크플로 B → 기준2~4 → ⑤ verify.sh. (Slack Webhook 발급 포함)
- **Phase 3 — Verify**: 4개 기준 전부 통과 확인, 실패 시 surgical 수정.

## 15. 프로덕션 전환 시 열린 결정 (메모)

- 사내 승인 LLM 게이트웨이 → OpenAI 호환/Anthropic 노드로 교체
- PII 스크러빙 강도(차단 vs 마스킹)
- 실제 Confluence 증분 동기화 + stale 문서 재랭킹 페널티
- 해결된 인시던트 resolution 자가 큐레이션 루프
- Alertmanager grouping/inhibition 1차 필터 활용
