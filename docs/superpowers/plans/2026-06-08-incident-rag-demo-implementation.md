# 장애대응 RAG 데모 구현 계획

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 모니터링 알림(webhook)을 받아 RAG로 인시던트 런북을 검색·합성해 원인/해결단계/출처/신뢰도를 Slack으로 보내는 데모를, n8n + pgvector + 원격 Ollama로 로컬 구동되게 만든다.

**Architecture:** n8n이 오케스트레이터(런타임). 절차 로직은 n8n Code 노드(JavaScript), 검색은 Postgres+pgvector SQL, 임베딩/LLM은 원격 Ollama HTTP 호출. 버전 민감한 LangChain 노드 대신 **HTTP Request + Postgres + Code 노드**로 구성해 결정적·재현 가능하게 한다. "테스트"는 `scripts/verify.sh`의 수용기준 4종(acceptance-test-driven).

**Tech Stack:** Docker Compose · n8n `1.74.1` · Postgres `pgvector/pgvector:pg16` · Ollama(원격 `http://100.127.31.87:11434`, `bge-m3` 임베딩 + `gemma4:26b` LLM) · JavaScript(Code 노드) · Bash(verify) · Slack Incoming Webhook

**참조 스펙:** `docs/superpowers/specs/2026-06-07-incident-rag-demo-design.md`

---

## File Structure (생성/수정 파일)

| 파일 | 책임 |
|---|---|
| `.gitignore` | `.env`, `out/` 제외 |
| `.env.example` | 환경변수 템플릿 (비밀값 없음) |
| `db/init.sql` | pgvector extension + `doc_chunks` + `seen_alerts` + 인덱스 |
| `docker-compose.yml` | n8n + postgres-pgvector 서비스 |
| `fixtures/sample-alert.json` | PaymentApprovalTimeout 알림 (수용기준 2·3) |
| `fixtures/unknown-alert.json` | RandomUnknownAlert 알림 (수용기준 4) |
| `n8n/workflows/indexing.json` | 워크플로 A(인덱싱) export |
| `n8n/workflows/query.json` | 워크플로 B(조회) export |
| `scripts/verify.sh` | 수용기준 4종 자동 검증 |
| `README.md` | 셋업/실행/검증 가이드 |
| `seed/incidents/*.md` | (생성 완료) 인시던트 런북 15종 |

**규칙:** 삭제 금지(스키마 additive만), surgical, `.env`는 커밋 금지. 커밋은 사용자가 git을 직접 운영하므로 각 Task 끝에서 **커밋 명령을 제안**하되 자동 실행하지 않는다.

---

## Task 0: Phase 0 — 환경 검증 (게이트)

**Files:** 없음 (검증만)

- [ ] **Step 1: Docker 데몬 동작 확인**

Run: `docker info >/dev/null 2>&1 && echo OK || echo "docker 데몬 미동작"`
Expected: `OK`

- [ ] **Step 2: 원격 Ollama 도달성 + 모델 확인 (호스트에서)**

Run: `curl -s http://100.127.31.87:11434/api/tags | jq -r '.models[].name' | sort`
Expected: 목록에 `bge-m3`(또는 `bge-m3:latest`)와 `gemma4:26b` 포함. 없으면 중단하고 사용자에게 보고.

- [ ] **Step 3: n8n 이미지 pull 가능 확인**

Run: `docker pull n8nio/n8n:1.74.1 >/dev/null 2>&1 && echo OK || echo "tag 없음 — 최신 안정 1.x로 교체 필요"`
Expected: `OK`. 실패 시 `docker pull n8nio/n8n:latest` 후 실제 버전을 확인해 compose의 tag를 그 버전으로 고정.

- [ ] **Step 4: pgvector 이미지 pull 확인**

Run: `docker pull pgvector/pgvector:pg16 >/dev/null 2>&1 && echo OK || echo FAIL`
Expected: `OK`

> Phase 0 결과를 사용자에게 보고하고 멈춘다. 모두 OK여야 다음으로 진행.

---

## Task 1: 프로젝트 스캐폴딩 (.gitignore, .env.example, out/)

**Files:**
- Create: `.gitignore`
- Create: `.env.example`
- Create: `out/.gitkeep`

- [ ] **Step 1: `.gitignore` 작성**

```gitignore
# secrets
.env

# runtime output (console/file 폴백)
out/
!out/.gitkeep

# n8n local
.n8n/
```

- [ ] **Step 2: `.env.example` 작성**

```dotenv
# --- Ollama (원격, Tailscale IP) ---
OLLAMA_BASE_URL=http://100.127.31.87:11434
EMBED_MODEL=bge-m3
LLM_PROVIDER=ollama
LLM_MODEL=gemma4:26b

# --- Postgres (벡터 스토어 + dedup) ---
POSTGRES_USER=incident
POSTGRES_PASSWORD=change-me
POSTGRES_DB=incident
PGVECTOR_TABLE=doc_chunks

# --- 출력 채널 ---
OUTPUT_CHANNEL=slack          # slack | telegram | console
SLACK_WEBHOOK_URL=
TELEGRAM_BOT_TOKEN=
TELEGRAM_CHAT_ID=

# --- RAG 파라미터 ---
CONFIDENCE_THRESHOLD=0.5
DEDUP_WINDOW_MIN=10
TOP_K=4
```

- [ ] **Step 3: `out/.gitkeep` 생성**

Run: `mkdir -p out && touch out/.gitkeep`

- [ ] **Step 4: 실제 `.env` 생성 (커밋 안 함)**

Run: `cp .env.example .env`
이후 사용자가 `SLACK_WEBHOOK_URL`을 Phase 2 후반에 채운다. `POSTGRES_PASSWORD`는 임의 값으로 바꾼다.

- [ ] **Step 5: 커밋 제안**

```bash
git add .gitignore .env.example out/.gitkeep
git commit -m "chore: project scaffolding (.gitignore, .env.example, out/)"
```

---

## Task 2: db/init.sql (스키마)

**Files:**
- Create: `db/init.sql`

- [ ] **Step 1: `db/init.sql` 작성**

```sql
CREATE EXTENSION IF NOT EXISTS vector;

-- 벡터 스토어 (테이블명 doc_chunks, bge-m3 = 1024차원)
CREATE TABLE IF NOT EXISTS doc_chunks (
  id        bigserial PRIMARY KEY,
  text      text NOT NULL,
  metadata  jsonb,
  embedding vector(1024)
);
CREATE INDEX IF NOT EXISTS doc_chunks_embedding_idx
  ON doc_chunks USING ivfflat (embedding vector_cosine_ops) WITH (lists = 10);

-- dedup 상태 (ephemeral bookkeeping, additive)
CREATE TABLE IF NOT EXISTS seen_alerts (
  fingerprint text PRIMARY KEY,
  alertname   text,
  service     text,
  seen_at     timestamptz DEFAULT now()
);
```

> 참고: `init.sql`은 Postgres 컨테이너 **최초 기동 시(빈 볼륨)만** 자동 실행된다. 재적용이 필요하면 Task 4에서 수동 실행 명령을 제공.

- [ ] **Step 2: 커밋 제안**

```bash
git add db/init.sql
git commit -m "feat: pgvector schema (doc_chunks, seen_alerts)"
```

---

## Task 3: docker-compose.yml

**Files:**
- Create: `docker-compose.yml`

- [ ] **Step 1: `docker-compose.yml` 작성**

```yaml
services:
  postgres:
    image: pgvector/pgvector:pg16
    container_name: incident-pg
    environment:
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: ${POSTGRES_DB}
    ports:
      - "5432:5432"
    volumes:
      - pgdata:/var/lib/postgresql/data
      - ./db/init.sql:/docker-entrypoint-initdb.d/init.sql:ro
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U ${POSTGRES_USER} -d ${POSTGRES_DB}"]
      interval: 5s
      timeout: 5s
      retries: 10

  n8n:
    image: n8nio/n8n:1.74.1
    container_name: incident-n8n
    ports:
      - "5678:5678"
    environment:
      - N8N_SECURE_COOKIE=false
      - N8N_RUNNERS_ENABLED=true
      - GENERIC_TIMEZONE=Asia/Seoul
      - N8N_RESTRICT_FILE_ACCESS_TO=/data
      - NODE_FUNCTION_ALLOW_BUILTIN=crypto
      - OLLAMA_BASE_URL=${OLLAMA_BASE_URL}
      - EMBED_MODEL=${EMBED_MODEL}
      - LLM_MODEL=${LLM_MODEL}
      - LLM_PROVIDER=${LLM_PROVIDER}
      - PGVECTOR_TABLE=${PGVECTOR_TABLE}
      - OUTPUT_CHANNEL=${OUTPUT_CHANNEL}
      - SLACK_WEBHOOK_URL=${SLACK_WEBHOOK_URL}
      - TELEGRAM_BOT_TOKEN=${TELEGRAM_BOT_TOKEN}
      - TELEGRAM_CHAT_ID=${TELEGRAM_CHAT_ID}
      - CONFIDENCE_THRESHOLD=${CONFIDENCE_THRESHOLD}
      - DEDUP_WINDOW_MIN=${DEDUP_WINDOW_MIN}
      - TOP_K=${TOP_K}
      - POSTGRES_USER=${POSTGRES_USER}
      - POSTGRES_PASSWORD=${POSTGRES_PASSWORD}
      - POSTGRES_DB=${POSTGRES_DB}
    volumes:
      - n8n_data:/home/node/.n8n
      - ./seed:/data/seed:ro
      - ./out:/data/out
    depends_on:
      postgres:
        condition: service_healthy

volumes:
  pgdata:
  n8n_data:
```

- [ ] **Step 2: 커밋 제안**

```bash
git add docker-compose.yml
git commit -m "feat: docker-compose (n8n + postgres-pgvector)"
```

---

## Task 4: 스택 기동 + DB/네트워크 검증

**Files:** 없음 (인프라 기동)

- [ ] **Step 1: 스택 기동**

Run: `docker compose up -d`
Expected: `incident-pg`, `incident-n8n` 두 컨테이너 healthy/running.

- [ ] **Step 2: 테이블 생성 확인 (수용기준 1의 전제)**

Run: `docker exec incident-pg psql -U incident -d incident -c "\dt"`
Expected: `doc_chunks`, `seen_alerts` 표시.
실패(init.sql 미적용) 시 수동 적용:
Run: `docker exec -i incident-pg psql -U incident -d incident < db/init.sql`

- [ ] **Step 3: pgvector extension 확인**

Run: `docker exec incident-pg psql -U incident -d incident -tAc "SELECT extname FROM pg_extension WHERE extname='vector'"`
Expected: `vector`

- [ ] **Step 4: 컨테이너 내부에서 원격 Ollama 도달 확인 (리스크 #1 검증)**

Run: `docker exec incident-n8n sh -c "wget -qO- http://100.127.31.87:11434/api/tags | head -c 200"`
Expected: JSON(`{"models":[...]}`) 출력. 실패하면 컨테이너→tailnet 라우팅 문제 → 호스트 라우팅/서브넷 점검 후 재시도. (이 단계 통과가 워크플로 진행의 전제)

- [ ] **Step 5: n8n UI 접속 확인**

브라우저로 `http://localhost:5678` 접속 → 최초 계정 생성. 이후 워크플로를 여기서 만든다.

---

## Task 5: fixtures 작성

**Files:**
- Create: `fixtures/sample-alert.json`
- Create: `fixtures/unknown-alert.json`

- [ ] **Step 1: `fixtures/sample-alert.json` (수용기준 2·3)**

```json
{
  "status": "firing",
  "labels": { "alertname": "PaymentApprovalTimeout", "service": "payment-approval", "severity": "critical" },
  "annotations": { "summary": "결제 승인 응답 지연", "description": "PG 응답 p99 8s, SocketTimeoutException 다수 발생" },
  "startsAt": "2026-06-07T10:00:00Z"
}
```

- [ ] **Step 2: `fixtures/unknown-alert.json` (수용기준 4)**

```json
{
  "status": "firing",
  "labels": { "alertname": "RandomUnknownAlert", "service": "mystery-service", "severity": "warning" },
  "annotations": { "summary": "알 수 없는 이상 신호", "description": "전혀 관련 없는 무작위 신호 xyzzy 발생, 카탈로그에 없는 패턴" },
  "startsAt": "2026-06-08T10:00:00Z"
}
```

- [ ] **Step 3: 커밋 제안**

```bash
git add fixtures/
git commit -m "feat: alert fixtures (sample + unknown)"
```

---

## Task 6: 워크플로 A — 인덱싱 (수용기준 1)

**Files:**
- Create(export): `n8n/workflows/indexing.json`

n8n UI에서 새 워크플로 "indexing"을 만들고 아래 노드를 순서대로 연결한다.

- [ ] **Step 1: Manual Trigger 노드 추가**

"Manual Trigger" 노드 1개.

- [ ] **Step 2: Read Files 노드 추가**

노드: **Read/Write Files from Disk** (이름을 `ReadFiles`로). Operation=`Read File(s) From Disk`, File Selector=`/data/seed/incidents/*.md`.

- [ ] **Step 3: Extract from File 노드 추가**

노드: **Extract from File**, Operation=`Text`, Source Binary Field=`data`. (바이너리 → `$json.data` 텍스트)

- [ ] **Step 4: Code 노드(청킹) 추가 — `SplitChunks`**

Mode=`Run Once for Each Item`. 코드:

```javascript
const raw = $json.data;
const fileName = $('ReadFiles').item.binary.data.fileName || 'unknown.md';

let title = '', service = '', alertname = '', updated_at = '';
const fm = raw.match(/^---\n([\s\S]*?)\n---\n?/);
let body = raw;
if (fm) {
  body = raw.slice(fm[0].length);
  for (const line of fm[1].split('\n')) {
    const m = line.match(/^(\w+):\s*(.*)$/);
    if (!m) continue;
    const k = m[1], v = m[2].trim();
    if (k === 'title') title = v;
    else if (k === 'service') service = v;
    else if (k === 'alertname') alertname = v;
    else if (k === 'updated_at') updated_at = v;
  }
}

const CHUNK = 768, OVERLAP = 96, STRIDE = CHUNK - OVERLAP;
const text = body.trim();
const chunks = [];
if (text.length <= CHUNK) {
  chunks.push(text);
} else {
  for (let i = 0; i < text.length; i += STRIDE) {
    chunks.push(text.slice(i, i + CHUNK));
    if (i + CHUNK >= text.length) break;
  }
}

return chunks.map((c, idx) => ({
  json: {
    text: c,
    metadata: { source_path: `seed/incidents/${fileName}`, title, service, alertname, updated_at, chunk: idx },
  },
}));
```

- [ ] **Step 5: HTTP Request 노드(임베딩) 추가 — `Embed`**

Method=POST, URL=`={{ $env.OLLAMA_BASE_URL }}/api/embeddings`, Body=JSON:
```json
{ "model": "={{ $env.EMBED_MODEL }}", "prompt": "={{ $json.text }}" }
```
응답에서 `$json.embedding`(길이 1024 배열)이 나온다. (Options에서 timeout을 60000ms로 늘려둔다)

- [ ] **Step 6: Postgres 노드(INSERT) 추가 — `InsertChunk`**

먼저 n8n에 **Postgres 자격증명** 생성: Host=`postgres`, Database=`incident`, User=`incident`, Password=`.env의 POSTGRES_PASSWORD`, Port=5432, SSL=disable.
Operation=`Execute Query`. Query:
```sql
INSERT INTO doc_chunks (text, metadata, embedding)
VALUES ($1, $2, $3::vector)
```
Query Parameters (순서대로):
- `={{ $('SplitChunks').item.json.text }}`
- `={{ JSON.stringify($('SplitChunks').item.json.metadata) }}`
- `={{ '[' + $json.embedding.join(',') + ']' }}`

- [ ] **Step 7: 연결 및 실행**

연결: Manual Trigger → ReadFiles → Extract → SplitChunks → Embed → InsertChunk.
"Test workflow" 실행. 15개 문서 × 청크가 INSERT 된다(임베딩 호출이 있어 수십 초 소요 가능).

- [ ] **Step 8: 수용기준 1 검증**

Run: `docker exec incident-pg psql -U incident -d incident -tAc "SELECT count(*) FROM doc_chunks"`
Expected: `> 0` (대략 40~70). 동시에 차원 확인:
Run: `docker exec incident-pg psql -U incident -d incident -tAc "SELECT vector_dims(embedding) FROM doc_chunks LIMIT 1"`
Expected: `1024` (틀리면 `db/init.sql`의 vector 차원과 모델 불일치 → 중단·보고).

- [ ] **Step 9: 워크플로 export + 커밋 제안**

n8n UI에서 워크플로 → `Download`(JSON) → `n8n/workflows/indexing.json`로 저장.
```bash
mkdir -p n8n/workflows
git add n8n/workflows/indexing.json
git commit -m "feat: workflow A (indexing) — seed md -> chunks -> bge-m3 -> pgvector"
```

---

## Task 7: 워크플로 B-1 — 수신·정규화·핑거프린트·dedup

**Files:** (Task 9에서 `n8n/workflows/query.json`로 export)

새 워크플로 "query"를 만든다.

- [ ] **Step 1: Webhook 노드 추가**

HTTP Method=POST, Path=`incident`, Respond=`Using 'Respond to Webhook' Node`.

- [ ] **Step 2: Code 노드(정규화) 추가 — `Normalize`**

Mode=`Run Once for Each Item`. 코드:

```javascript
const b = $json.body ?? $json;
const a = (Array.isArray(b.alerts) && b.alerts.length) ? b.alerts[0] : b;
const alertname = a.labels?.alertname ?? 'UnknownAlert';
const service = a.labels?.service ?? 'unknown';
const description = a.annotations?.description ?? a.annotations?.summary ?? '';

let norm = description
  .replace(/\b[0-9a-f]{8}-[0-9a-f-]{8,}\b/gi, '<ID>')
  .replace(/\b[0-9a-f-]{16,}\b/gi, '<ID>')
  .replace(/\b\d+(?:\.\d+)?\s*(ms|s|m|h|%|MB|GB|KB)\b/gi, '<N>$1')
  .replace(/\b\d+(?:\.\d+)?\b/g, '<N>')
  .trim();

return [{ json: { alertname, service, description, normalized_message: norm } }];
```

- [ ] **Step 3: Code 노드(핑거프린트) 추가 — `Fingerprint`**

```javascript
const crypto = require('crypto');
const { service, alertname, normalized_message } = $json;
const fingerprint = crypto.createHash('sha1')
  .update(`${service}:${alertname}:${normalized_message}`)
  .digest('hex');
return [{ json: { ...$json, fingerprint } }];
```
(이게 동작하려면 compose에 `NODE_FUNCTION_ALLOW_BUILTIN=crypto` 설정 필요 — Task 3에 포함됨)

- [ ] **Step 4: Postgres 노드(dedup 조회) 추가 — `CheckDup`**

Operation=Execute Query:
```sql
SELECT count(*)::int AS dup
FROM seen_alerts
WHERE fingerprint = $1
  AND seen_at > now() - make_interval(mins => $2)
```
Params: `={{ $json.fingerprint }}`, `={{ parseInt($env.DEDUP_WINDOW_MIN) }}`.

- [ ] **Step 5: IF 노드 추가 — `IsDup`**

Condition(Number): `={{ $json.dup }}` **greater than** `0`.
- TRUE 분기(중복) → Step 6
- FALSE 분기(신규) → Step 7

- [ ] **Step 6: 중복 분기 — Set + Respond**

TRUE 분기에 **Set** 노드 `SuppressedOut`: 필드 `suppressed`=`true`(boolean), `fingerprint`=`={{ $('Fingerprint').item.json.fingerprint }}`. 이어서 **Respond to Webhook** 노드 `RespondSuppressed`(Respond With=JSON, Body=`={{ $json }}`).

- [ ] **Step 7: 신규 분기 — dedup 기록 (Postgres) `RecordSeen`**

FALSE 분기에 Postgres Execute Query:
```sql
INSERT INTO seen_alerts (fingerprint, alertname, service, seen_at)
VALUES ($1, $2, $3, now())
ON CONFLICT (fingerprint) DO UPDATE SET seen_at = now()
```
Params: `={{ $('Fingerprint').item.json.fingerprint }}`, `={{ $('Normalize').item.json.alertname }}`, `={{ $('Normalize').item.json.service }}`.

- [ ] **Step 8: 부분 검증**

워크플로를 임시 활성화하고:
Run: `curl -s -X POST http://localhost:5678/webhook/incident -H 'Content-Type: application/json' --data @fixtures/sample-alert.json`
Expected: 아직 검색/응답 노드가 없으니 에러 없이 RecordSeen까지 실행됨(실행 로그로 확인). seen_alerts에 1행:
Run: `docker exec incident-pg psql -U incident -d incident -tAc "SELECT count(*) FROM seen_alerts"`
Expected: `1`

---

## Task 8: 워크플로 B-2 — 임베딩·검색·신뢰도·폴백

**Files:** (Task 9에서 export)

`RecordSeen`(신규 분기) 뒤에 이어 붙인다.

- [ ] **Step 1: Code 노드(PII 마스킹) 추가 — `MaskPII`**

```javascript
const src = $('Normalize').item.json;
const masked = src.normalized_message
  .replace(/[\w.+-]+@[\w.-]+\.\w+/g, '<EMAIL>')
  .replace(/\b01[016789]-?\d{3,4}-?\d{4}\b/g, '<PHONE>');
return [{ json: { ...src, query_text: masked } }];
```

- [ ] **Step 2: HTTP Request 노드(쿼리 임베딩) 추가 — `EmbedQuery`**

Method=POST, URL=`={{ $env.OLLAMA_BASE_URL }}/api/embeddings`, Body JSON:
```json
{ "model": "={{ $env.EMBED_MODEL }}", "prompt": "={{ $json.query_text }}" }
```

- [ ] **Step 3: Postgres 노드(top-k 검색) 추가 — `Retrieve`**

Operation=Execute Query:
```sql
SELECT text,
       metadata,
       1 - (embedding <=> $1::vector) AS score
FROM doc_chunks
ORDER BY embedding <=> $1::vector
LIMIT $2
```
Params: `={{ '[' + $json.embedding.join(',') + ']' }}`, `={{ parseInt($env.TOP_K) }}`.
(여러 행 → 여러 item 반환)

- [ ] **Step 4: Code 노드(신뢰도 평가) 추가 — `Assess`**

Mode=`Run Once for All Items`. 코드:

```javascript
const rows = $input.all().map(i => i.json);
const threshold = parseFloat($env.CONFIDENCE_THRESHOLD ?? '0.5');
const confidence = rows.length ? Number(rows[0].score) : 0;
const fallback = !rows.length || confidence < threshold;

const parseMeta = (m) => (typeof m === 'string' ? JSON.parse(m) : m) || {};
const context = rows.map((r, i) => {
  const m = parseMeta(r.metadata);
  return `[#${i + 1}] (source: ${m.source_path}, score: ${Number(r.score).toFixed(3)})\n${r.text}`;
}).join('\n\n');
const sources = [...new Set(rows.map(r => parseMeta(r.metadata).source_path).filter(Boolean))];

const alert = $('Normalize').first().json;
return [{ json: { confidence, fallback, threshold, context, sources, alert } }];
```

- [ ] **Step 5: IF 노드 추가 — `NeedFallback`**

Condition(Boolean): `={{ $json.fallback }}` **is true**.
- TRUE → Step 6 (폴백)
- FALSE → Task 9 (LLM 합성)

- [ ] **Step 6: 폴백 분기 — Set `FallbackOut`**

필드:
- `root_cause` (string) = `관련 문서 없음 — 수동 확인 필요`
- `steps` (array) = `={{ [] }}`
- `sources` (array) = `={{ $json.sources }}`
- `confidence` (number) = `={{ $json.confidence }}`
- `suppressed` (boolean) = `false`

(이 분기는 Task 9 Step 5의 출력 포맷 노드로 합류한다 → 수용기준 4)

- [ ] **Step 7: 부분 검증 (폴백 경로)**

워크플로 활성화 후:
Run: `curl -s -X POST http://localhost:5678/webhook/incident -H 'Content-Type: application/json' --data @fixtures/unknown-alert.json`
Expected: (Task 9 합류 전이면 실행 로그에서 NeedFallback=TRUE 확인) 최종 응답에 `관련 문서 없음`이 포함되는지는 Task 9 완료 후 확정.

---

## Task 9: 워크플로 B-3 — LLM 합성·검증·출력·응답

**Files:**
- Create(export): `n8n/workflows/query.json`

`NeedFallback`의 FALSE 분기에서 시작.

- [ ] **Step 1: HTTP Request 노드(LLM 합성) 추가 — `Synthesize`**

Method=POST, URL=`={{ $env.OLLAMA_BASE_URL }}/api/chat`, timeout=120000ms. Body JSON:
```json
{
  "model": "={{ $env.LLM_MODEL }}",
  "stream": false,
  "format": "json",
  "messages": [
    { "role": "system", "content": "너는 SRE 장애대응 보조다. 반드시 아래 규칙을 지켜라. (1) 제공된 <context> 문서에만 근거해 한국어로 답한다. 문서에 없는 내용은 절대 지어내지 않는다. (2) 근거가 부족하면 root_cause를 \"불충분\"으로 하고 confidence를 낮춘다. (3) 출력은 반드시 유효한 JSON 하나만: {\"root_cause\": string, \"steps\": string[], \"sources\": string[], \"confidence\": number}. steps는 실행 가능한 조치 목록, sources는 근거 문서의 source_path." },
    { "role": "user", "content": "=알림: {{ $json.alert.alertname }} / 서비스: {{ $json.alert.service }}\n증상: {{ $json.alert.description }}\n\n<context>\n{{ $json.context }}\n</context>" }
  ]
}
```
응답: `$json.message.content`(JSON 문자열).

- [ ] **Step 2: Code 노드(검증) 추가 — `Validate`**

```javascript
let parsed = {};
try { parsed = JSON.parse($json.message?.content ?? '{}'); } catch (e) { parsed = {}; }
const carry = $('Assess').first().json;
return [{ json: {
  root_cause: parsed.root_cause ?? '불충분',
  steps: Array.isArray(parsed.steps) ? parsed.steps : [],
  sources: (Array.isArray(parsed.sources) && parsed.sources.length) ? parsed.sources : carry.sources,
  confidence: typeof parsed.confidence === 'number' ? parsed.confidence : carry.confidence,
  suppressed: false,
} }];
```

- [ ] **Step 3: NoOp/Merge로 두 분기 합류 — `Combine`**

`Validate`(정상)와 `FallbackOut`(폴백)을 **둘 다** 다음 `FormatOutput`으로 연결한다(별도 Merge 노드 없이 두 입력을 같은 노드로 연결). 어느 분기든 동일한 필드 셋(`root_cause/steps/sources/confidence/suppressed`)을 갖는다.

- [ ] **Step 4: Code 노드(출력 포맷) 추가 — `FormatOutput`**

```javascript
const r = $json;
const stepsTxt = (r.steps && r.steps.length)
  ? r.steps.map((s, i) => `${i + 1}. ${s}`).join('\n') : '—';
const text =
`:rotating_light: *장애 분석*
*원인:* ${r.root_cause}
*신뢰도:* ${Number(r.confidence).toFixed(2)}
*해결 단계:*
${stepsTxt}
*출처:* ${(r.sources && r.sources.length) ? r.sources.join(', ') : '—'}`;
return [{ json: { ...r, slack_text: text } }];
```

- [ ] **Step 5: Switch 노드(출력 채널) 추가 — `Route`**

Mode=Rules, on `={{ $env.OUTPUT_CHANNEL }}`:
- `slack` → Step 6 (Slack)
- `console` → Step 7 (파일)
- 기본/`telegram` → 데모에선 Slack과 동일 처리하거나 파일 폴백(여기선 slack/console만 구현, telegram은 README에 문서화)

- [ ] **Step 6: HTTP Request 노드(Slack) 추가 — `SendSlack`**

Method=POST, URL=`={{ $env.SLACK_WEBHOOK_URL }}`, Body JSON: `{ "text": "={{ $json.slack_text }}" }`.
(`SLACK_WEBHOOK_URL` 비어 있으면 Continue On Fail 켜서 파이프라인이 죽지 않게)

- [ ] **Step 7: Write File 노드(console 폴백) 추가 — `WriteFile`**

**Read/Write Files from Disk**, Operation=Write, File Path=`=/data/out/{{ $json.alert?.alertname || 'result' }}-{{ $now.toMillis() }}.json`, Input Binary 또는 텍스트로 `={{ JSON.stringify($json, null, 2) }}`. (간단히 하려면 Code 노드로 바이너리 변환 후 Write)

- [ ] **Step 8: Respond to Webhook 노드 추가 — `RespondMain`**

모든 출력 분기 뒤에 연결. Respond With=JSON, Body=`={{ { root_cause: $json.root_cause, steps: $json.steps, sources: $json.sources, confidence: $json.confidence, suppressed: $json.suppressed } }}`.

- [ ] **Step 9: 워크플로 활성화 + 통합 스모크 검증**

워크플로를 **Active**로 전환(프로덕션 webhook `/webhook/incident` 활성).
Run: `curl -s -X POST http://localhost:5678/webhook/incident -H 'Content-Type: application/json' --data @fixtures/sample-alert.json | jq .`
Expected: `root_cause`/`steps`(비어있지 않음)/`sources`(payment-approval-timeout 포함)/`confidence`(≥ threshold) 포함.

- [ ] **Step 10: export + 커밋 제안**

n8n UI → Download → `n8n/workflows/query.json`.
```bash
git add n8n/workflows/query.json
git commit -m "feat: workflow B (query) — normalize/dedup/retrieve/synthesize/output"
```

---

## Task 10: scripts/verify.sh (수용기준 4종)

**Files:**
- Create: `scripts/verify.sh`

- [ ] **Step 1: `scripts/verify.sh` 작성**

```bash
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source .env; set +a

PGEXEC() { docker exec incident-pg psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -tAc "$1"; }
WEBHOOK="http://localhost:5678/webhook/incident"
PASS=0; FAIL=0
ok(){ echo "  ✅ $1"; PASS=$((PASS+1)); }
no(){ echo "  ❌ $1"; FAIL=$((FAIL+1)); }

# 테스트 재현성: ephemeral dedup bookkeeping을 테스트 alertname 한정으로 리셋
# (doc_chunks/seed 등 지식 데이터는 건드리지 않음 — '삭제 금지'의 보호 대상이 아님)
echo "[reset] seen_alerts (테스트 alertname 한정)"
PGEXEC "DELETE FROM seen_alerts WHERE alertname IN ('PaymentApprovalTimeout','RandomUnknownAlert')" >/dev/null

echo "[1] 인덱싱: doc_chunks > 0"
CNT=$(PGEXEC "SELECT count(*) FROM doc_chunks" | tr -d '[:space:]')
{ [ -n "$CNT" ] && [ "$CNT" -gt 0 ]; } && ok "doc_chunks=$CNT" || no "doc_chunks 비어있음"

echo "[2] 조회 정확도: PaymentApprovalTimeout"
R1=$(curl -s -X POST "$WEBHOOK" -H 'Content-Type: application/json' --data @fixtures/sample-alert.json)
if echo "$R1" | jq . >/dev/null 2>&1; then
  SRC=$(echo "$R1" | jq -r '(.sources // []) | join(",")')
  CONF=$(echo "$R1" | jq -r '.confidence // 0')
  NSTEPS=$(echo "$R1" | jq -r '(.steps // []) | length')
  echo "$SRC" | grep -q "payment-approval-timeout" && ok "top source=payment-approval-timeout" || no "출처 불일치: $SRC"
  awk "BEGIN{exit !($CONF >= $CONFIDENCE_THRESHOLD)}" && ok "confidence $CONF ≥ $CONFIDENCE_THRESHOLD" || no "confidence $CONF < $CONFIDENCE_THRESHOLD"
  { [ "$NSTEPS" -gt 0 ]; } && ok "해결 단계 $NSTEPS개" || no "해결 단계 없음"
else
  no "응답이 JSON 아님: $R1"
fi

echo "[3] dedup: 동일 알림 재투입 → suppressed"
R2=$(curl -s -X POST "$WEBHOOK" -H 'Content-Type: application/json' --data @fixtures/sample-alert.json)
echo "$R2" | jq -e '.suppressed == true' >/dev/null 2>&1 && ok "2번째 suppressed" || no "suppressed 아님: $R2"

echo "[4] 폴백(환각 방지): RandomUnknownAlert"
R3=$(curl -s -X POST "$WEBHOOK" -H 'Content-Type: application/json' --data @fixtures/unknown-alert.json)
echo "$R3" | jq -r '.root_cause // ""' | grep -q "관련 문서 없음" && ok "폴백 동작(없는 해결책 안 지어냄)" || no "폴백 실패: $R3"

echo "------------------------------"
echo "결과: PASS=$PASS  FAIL=$FAIL"
[ "$FAIL" -eq 0 ] && echo "🎉 모든 수용 기준 통과" || { echo "일부 실패"; exit 1; }
```

- [ ] **Step 2: 실행 권한**

Run: `chmod +x scripts/verify.sh`

- [ ] **Step 3: 전체 검증 실행**

전제: 스택 up, indexing 1회 실행됨, query 워크플로 Active, `.env`에 `SLACK_WEBHOOK_URL` 채워짐.
Run: `./scripts/verify.sh`
Expected: `PASS=5 FAIL=0`(체크 항목 5개) → `🎉 모든 수용 기준 통과`.

- [ ] **Step 4: 커밋 제안**

```bash
git add scripts/verify.sh
git commit -m "test: verify.sh (수용기준 4종 자동 검증)"
```

---

## Task 11: 임계값 보정 + README + 최종 확인 (Phase 3)

**Files:**
- Create: `README.md`

- [ ] **Step 1: confidence 임계값 보정**

수용기준 2(통과)와 4(폴백)가 동시에 만족되도록 조정:
- 기준 2 실패(confidence < threshold) → `.env`의 `CONFIDENCE_THRESHOLD`를 낮춤(예: 0.45)
- 기준 4 실패(unknown인데 통과) → threshold를 높임
변경 후 `docker compose up -d` 재적용(n8n env 반영) 후 `./scripts/verify.sh` 재실행. 통과하는 값으로 고정하고 그 값을 README에 기록.

- [ ] **Step 2: `README.md` 작성**

```markdown
# 장애대응 RAG 데모

알림(webhook) → RAG 검색(인시던트 런북) → 원인·해결단계·출처·신뢰도 합성 → Slack 전송.
n8n + Postgres(pgvector) + 원격 Ollama(bge-m3 / gemma4:26b).

## 사전 준비
- Docker, 원격 Ollama(`http://100.127.31.87:11434`)에 `bge-m3`, `gemma4:26b` pull
- Slack Incoming Webhook URL 발급 후 `.env`의 `SLACK_WEBHOOK_URL`에 입력

## 셋업
1. `cp .env.example .env` 후 `POSTGRES_PASSWORD`, `SLACK_WEBHOOK_URL` 채우기
2. `docker compose up -d`
3. `http://localhost:5678` 접속 → 계정 생성
4. `n8n/workflows/indexing.json`, `query.json` import
5. indexing 워크플로 1회 실행(시드 적재), query 워크플로 Active 전환

## 검증
`./scripts/verify.sh` → 수용기준 4종 자동 확인.

## 수용 기준
1. 인덱싱: `doc_chunks > 0`
2. 조회: PaymentApprovalTimeout → 결제 타임아웃 문서 top-1, confidence ≥ 임계값, 해결단계+출처 포함
3. dedup: 동일 알림 window 내 2회 → 2번째 suppressed
4. 폴백: 매칭 없는 알림 → "관련 문서 없음"(환각 금지)

## 파라미터(.env)
`CONFIDENCE_THRESHOLD`(보정값 기록), `DEDUP_WINDOW_MIN=10`, `TOP_K=4`, `OUTPUT_CHANNEL=slack|telegram|console`.

## 출력 채널
- `slack`: `SLACK_WEBHOOK_URL`
- `telegram`: `TELEGRAM_BOT_TOKEN`+`TELEGRAM_CHAT_ID` (HTTP 노드 URL만 교체)
- `console`: `out/`에 JSON 파일

## 비고
- LLM 교체: `LLM_PROVIDER=anthropic`로 Synthesize 노드를 Anthropic 엔드포인트로 교체 가능(데모 비차단).
- PDF 책 보조 코퍼스는 향후 확장(현재 폐기).
```

- [ ] **Step 3: 최종 전체 검증**

Run: `./scripts/verify.sh`
Expected: 전부 PASS. Slack 채널에 분석 메시지 도착 확인.

- [ ] **Step 4: 커밋 제안**

```bash
git add README.md .env.example
git commit -m "docs: README + 임계값 보정값 기록"
```

---

## Self-Review (작성자 체크 결과)

**Spec coverage:**
- 스택(§4) → Task 3. 스키마(§6) → Task 2. 정규화/핑거프린트/dedup(§7) → Task 7. 출력 채널(§8) → Task 9 Step 5~7. 환경변수(§10) → Task 1. 리스크 #1(Ollama 도달성) → Task 4 Step 4. 수용기준(§9) → Task 6 Step 8, Task 10. 시드 15종 → 생성 완료(전제).
- 갭 없음.

**Placeholder scan:** 모든 Code/SQL/compose/verify 본문은 실제 코드. "적절히 처리" 류 없음. (telegram 출력은 의도적으로 README 문서화로 한정 — slack/console만 구현, 명시됨.)

**Type consistency:** 노드 간 참조 일관 — `Normalize`(alertname/service/description/normalized_message) → `Fingerprint`(+fingerprint) → `CheckDup`(dup) → `Assess`(confidence/fallback/context/sources/alert) → `Validate`/`FallbackOut`(root_cause/steps/sources/confidence/suppressed) → `FormatOutput`(slack_text). `$('NodeName')` 참조명이 정의된 노드명과 일치.

**알려진 리스크(실행 중 확인):**
- n8n 노드명/옵션은 1.74.1 기준 — 버전 차이 시 동등 노드로 대체.
- 컨테이너→Tailscale Ollama 도달(Task 4 Step 4)이 전체 전제.
- `crypto` require는 `NODE_FUNCTION_ALLOW_BUILTIN=crypto`에 의존(compose 포함).
- 임계값은 Task 11에서 데이터에 맞춰 보정.
