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
`CONFIDENCE_THRESHOLD`(기본 0.5, 보정 가능), `DEDUP_WINDOW_MIN=10`, `TOP_K=4`, `OUTPUT_CHANNEL=slack|telegram|console`.

## 출력 채널
- `slack`: `SLACK_WEBHOOK_URL`
- `telegram`: `TELEGRAM_BOT_TOKEN`+`TELEGRAM_CHAT_ID` (HTTP 노드 URL만 교체)
- `console`: `out/`에 JSON 파일

## 비고
- LLM 교체: `LLM_PROVIDER=anthropic`로 Synthesize 노드를 Anthropic 엔드포인트로 교체 가능(데모 비차단).
- PDF 책 보조 코퍼스는 향후 확장(현재 폐기).
