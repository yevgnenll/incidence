---
title: TLS 인증서 만료 임박/만료
service: api-gateway
alertname: TlsCertExpiringSoon
severity: critical
tags: [tls, certificate, api-gateway, ssl, acme]
updated_at: 2026-03-18
---

# TLS 인증서 만료 임박/만료

## 증상
- 만료 임박(D-7) 경보 발생 또는 인증서 만료 후 `certificate has expired` 에러
- 클라이언트 핸드셰이크 실패: `javax.net.ssl.SSLHandshakeException: PKIX path validation failed: java.security.cert.CertPathValidatorException: validity check failed`
- `curl: (60) SSL certificate problem: certificate has expired`, 브라우저 `NET::ERR_CERT_DATE_INVALID`
- 게이트웨이 5xx 급증, 다운스트림 mTLS 호출에서 `sun.security.validator.ValidatorException`

## 영향
- API Gateway를 통한 모든 외부 트래픽 차단(결제/인증 API 포함), 전면 서비스 중단 가능
- 파트너사 웹훅/콜백 수신 실패로 정산·알림 지연

## 원인 (가설)
- cert-manager/ACME 자동 갱신 실패(레이트리밋, HTTP-01/DNS-01 challenge 실패) 또는 자동 갱신 미설정
- 수동 발급 인증서의 갱신 일정 누락, 담당자 변경으로 인한 절차 유실
- 중간(체인) 인증서 누락으로 일부 클라이언트에서 신뢰 체인 검증 실패

## 해결 단계
1. **만료일 확인** — `echo | openssl s_client -connect gw.example.com:443 -servername gw.example.com 2>/dev/null | openssl x509 -noout -dates`로 `notAfter` 확인. 파일은 `openssl x509 -enddate -noout -in cert.pem`.
2. **자동 갱신 상태 점검·복구** — `kubectl describe certificate <name> -n istio-system`, `kubectl get certificaterequest,order,challenge`로 cert-manager 상태 확인. challenge 실패 시 DNS/HTTP 라우팅 교정, ACME 레이트리밋이면 staging 검증 후 재시도.
3. **신규 인증서 발급·배포(전체 체인 포함)** — 갱신 인증서를 leaf + intermediate 풀체인(`fullchain.pem`)으로 시크릿 갱신 후 게이트웨이 핫리로드. `openssl s_client ... -showcerts`로 체인 완전성 검증.
4. **만료 모니터링 경보 정비** — `probe_ssl_earliest_cert_expiry`(blackbox-exporter) 기반 30/14/7일 단계 경보 설정, 자동 갱신 7일 전 미수행 시 알림.

## 검증
- `openssl s_client`로 새 `notAfter`가 충분한 잔여기간(>30일)인지, 체인이 root까지 완결되는지 확인
- 외부에서 SSL Labs/`curl -v https://gw...` 핸드셰이크 성공 및 게이트웨이 5xx 정상화 확인

## 예방 / 후속
- cert-manager 자동 갱신을 표준화하고 갱신 실패를 critical 경보로 승격
- 인증서 인벤토리(도메인/발급기관/만료일) 대장 관리, 30일 전 갱신 SLO 수립
