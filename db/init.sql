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
