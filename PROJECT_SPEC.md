# ClearLedger 프로젝트 설계 명세서 (PROJECT_SPEC)

본 문서는 ClearLedger 서비스의 요구사항, 아키텍처, SLI/SLO, 보안·가용성 시나리오 및 단계별 구현 로드맵을 정의하는 단일 진실 공급원(Single Source of Truth)입니다.

---

## 1. 서비스 개요
- **서비스명**: ClearLedger
- **대상 사용자**: 소규모 모임·학회·스터디의 총무(관리자) 및 일반 구성원
- **핵심 가치**: 공금 잔액과 입출금 내역, 영수증 증빙을 투명하고 안전하게 공개·관리하는 경량 웹 플랫폼

---

## 2. 핵심 기능

ClearLedger는 다중 웹 서버(`web01`, `web02`) 로드밸런싱 환경에서도 세션이 유지되도록 **Stateless JWT 인증**(`Authorization: Bearer <token>`)과 **모임별 5단계 RBAC**(`OWNER` 회장 · `VICE_OWNER` 부회장 · `TREASURER` 총무 · `AUDITOR` 감사 · `MEMBER` 모임원)를 기반으로 동작합니다.

| 구분 | 메서드 및 경로 | 접근 권한 | 핵심 동작 및 요구사항 |
| :--- | :--- | :--- | :--- |
| 회원가입 · 로그인 · 내 정보 | `POST /api/auth/register`, `POST /api/auth/login`, `GET/PATCH /api/auth/me`, `PATCH /api/auth/password` | 공개 / 인증 사용자 | 비밀번호 해시 저장(`scrypt`/PBKDF2), 비밀번호 재입력 일치 검증, 32바이트 이상 HS256 JWT 발급(Stateless) |
| 모임 생성 · 조회 · 설정 | `GET/POST /api/groups`, `PATCH/DELETE /api/groups/<id>` | 인증 사용자 / 회장(`OWNER`) | 누구나 새 모임 생성 가능(생성자가 자동 `OWNER`), 소속 모임 전환, 모임 수정·삭제는 `OWNER` 전용 |
| 회원 검색 · 초대 · 역할 관리 | `GET /api/users/search`, `GET/POST /api/groups/<id>/members`, `PATCH/DELETE /api/groups/<id>/members/<uid>`, `POST /api/groups/<id>/transfer-owner` | 모임원 / 회장·부회장 | 회원 아이디 검색 및 초대, 5단계 역할 변경·회장 위임(`OWNER` 전용), 부회장은 일반 `MEMBER` 초대·제거만 가능 |
| 모임별 잔액 확인 | `GET /api/groups/<id>/balance` | 해당 모임원 전체 | 현재 잔액, 누적 수입/지출, 카테고리별 지출 합계, 최신 잔액 인증 사진 정보 반환 (Redis Cache-Aside, `?nocache=1` 지원) |
| 입출금 내역 조회 · 내보내기 | `GET /api/groups/<id>/transactions`, `/transactions/export`, `/transactions/export.pdf` | 해당 모임원 전체 | 유형·카테고리·월·키워드 필터링, 페이지네이션, 기간별 합계, CSV 및 한글 PDF 결산 보고서 저장 (Redis Cache-Aside) |
| 장부 등록 · 수정 · 삭제 + 증빙 | `POST /api/groups/<id>/transactions`, `PATCH/DELETE /api/groups/<id>/transactions/<tx_id>` | `OWNER`, `VICE_OWNER`, `TREASURER` | 역할 검증(403 차단), 영수증·통장 잔액 사진(5MB·Magic Bytes 검증·SHA-256) 로컬/S3 저장, 수정 전/후 Diff 감사 로그 기록, Redis 캐시 즉시 무효화 |
| 증빙 자료 보호 조회 | `GET /receipts/<filename>`, `GET /proofs/<filename>` | 해당 모임원 전체 | JWT 인증 및 모임 소속 검증 후 파일 제공 (`secure_filename` 경로 탐색 차단) |
| 감사 로그 조회 · 내보내기 | `GET /api/groups/<id>/audit`, `/audit/export` | `OWNER`, `VICE_OWNER`, `AUDITOR` | **총무(`TREASURER`) 접근 403 차단**, 다중 작업 유형 필터, 입력 기간(`occurred`)·등록 기간(`created`) 이중 조회, CSV 내보내기 |
| 헬스체크 · 관측성 | `GET /healthz`, `GET /api/health`, `GET /metrics` | 로드밸런서 / Prometheus | `/healthz` 외부 의존성 없는 HTTP 200 반환, `/metrics` 요청 수·캐시 히트/미스·인증 차단 수 노출 |

---

## 3. 규모 가정
- **등록 모임 수**: 1,000개
- **전체 사용자 수**: 20,000명
- **최대 동시 접속자 수**: 1,000명 (월말 결산·감사 시점의 고해상도 영수증 PDF 렌더링 및 대량 감사 로그 조회 포함)

---

## 4. 우선순위 및 수치 목표 (SLI/SLO)

### 1순위: 보안·규제
| 지표(SLI) | 목표(SLO) | 구현 및 검증 기준 |
| :--- | :--- | :--- |
| IaC/컨테이너 정적 취약점 | Trivy / Checkov `HIGH`·`CRITICAL` **0건** | CI 및 로컬 정적 분석 통과 |
| 전송 구간 암호화 | TLS(HTTPS) 적용률 **100%** | Nginx 443 종단, 80 → 301 강제 리다이렉트 |
| 내부 데이터 계층 격리 | DB·Redis·스토리지 외부 직접 접근 **0건** | 내부망 격리 및 방화벽/보안그룹 통제 |
| 비인가 쓰기 요청 차단 | 비인가 쓰기·감사 조회 차단율 **100%** | 유효하지 않은 JWT에 HTTP 401, 권한 없는 역할 요청에 HTTP 403 반환 |
| 회계 변경 감사 추적 | 감사 로그(`audit_logs`) 기록률 **100%** | 모든 내역 등록·변경 트랜잭션에 감사 로그 동시 기록 |

### 2순위: 가용성
| 지표(SLI) | 목표(SLO) | 구현 및 검증 기준 |
| :--- | :--- | :--- |
| 서비스 가용성 | **99.9%** (월 에러버짓 약 43분) | 웹 계층 이중화 및 헬스체크 기반 라우팅 |
| 웹 노드 장애 페일오버 | 웹 서버 1대 장애 시 무중단 페일오버 **10초 이내** | `lb01` 업스트림 헬스체크 및 `web01`/`web02` 이중화 |
| 데이터 백업·복구 목표 | DB 및 영수증 파일 **RPO 15분 / RTO 10분** | 정기 백업 스크립트 및 복구 리허설 검증 |

### 트레이드오프 (후순위 양보 사항)
- **초저비용(비용 효율) 양보**: 웹 계층 이중화(`web01`, `web02`) 및 상위 컴퓨트 오퍼링(`Large`/`XLarge`) 배치를 통해 비용 효율성을 일부 양보하는 대신, 피크 트래픽(동접 1,000명) 대비 충분한 안전율과 데이터·관측 통합 노드(`data01`)의 I/O·메모리 여유를 확보하여 가용성과 안정성을 우선한다.
- **극단적 쓰기 저지연 양보**: 영수증 파일 검증·해시 처리, 공유 스토리지 저장 및 감사 로그(`audit_logs`) 동기 기록으로 인해 쓰기 요청은 **p95 < 400ms** 수준을 허용한다.

---

## 5. 인프라 아키텍처 (Solid Cloud 자원 배치)
Solid Cloud 할당 한도 **24 vCPU / 48 GiB RAM** 중 **20 vCPU / 40 GiB RAM**을 사용합니다.

| 노드명 | 스펙 (vCPU / RAM) | 네트워크 영역 | 역할 및 배치 구성요소 |
| :--- | :--- | :--- | :--- |
| `lb01` | Large (4 vCPU / 8 GiB) | 경계 (DMZ) | Nginx 리버스 프록시 및 로드밸런서, TLS(443, 80→301) 종단, 업로드 크기 제한, Rate Limit |
| `web01` | Large (4 vCPU / 8 GiB) | 내부망 | Stateless ClearLedger 앱 컨테이너 (1호기) |
| `web02` | Large (4 vCPU / 8 GiB) | 내부망 | Stateless ClearLedger 앱 컨테이너 (2호기, 이중화) |
| `data01` | XLarge (8 vCPU / 16 GiB) | 내부망 | MariaDB 11.4 + Redis 7.4 (`requirepass` 활성화) + 영수증 공유 스토리지 (SeaweedFS 3.79 S3 호환) + Prometheus/Grafana 통합 배치 *(향후 운영 확장 시 관측 서버 별도 분리 대상)* |
| **합계** | **20 vCPU / 40 GiB** | — | 한도(24 vCPU / 48 GiB) 대비 **4 vCPU / 8 GiB** 여유 확보 |

---

## 6. 시나리오 대응 계획 (필수 2종)

### 1) S4 보안 사고 시나리오 (필수)
- **상황**: 더미 총무 토큰 유출 및 비정상 대량 조회·외부 통신 시도 발생
- **대응 절차**:
  1. 이상 트래픽 출발지 방화벽 차단 및 침해 범위 확인
  2. 총무 토큰 즉시 로테이션(교체) 및 재배포
  3. Nginx Rate Limit 정책 적용·강화
  4. 저장소 시크릿 스캔(`gitleaks`) 적용으로 재발 방지

### 2) S1 장애 시나리오 (필수)
- **상황**: 월말 결산 공시 트래픽 집중 중 `web01` 인스턴스(또는 앱 컨테이너) 중단
- **대응 절차**:
  1. Prometheus/Alertmanager 알람을 통한 장애 자동 탐지
  2. `lb01` 헬스체크 전환을 통한 `web02` 무중단 페일오버 소요 시간(목표 10초 이내) 측정
  3. `web01` 복구 및 서비스 풀 재투입
  4. 장애 구간 전후 DB·Redis·영수증 스토리지 데이터 정합성 검증

---

## 7. 전체 Phase 로드맵

| Phase | 브랜치명 | 주요 산출물 및 목표 | 진행 현황 |
| :--- | :--- | :--- | :--- |
| **Phase 0** | `main` | `.gitignore`, `GEMINI.md`, `PROJECT_SPEC.md` 초기 보안 방어선 및 단일 진실 공급원 명세 세팅 | **완료** |
| **Phase 1~2** | `feat/clearledger-app` | ClearLedger 백엔드·프론트엔드 분리 풀스택 웹, 멀티스테이지 비루트(`USER 10001`) `Dockerfile`, Trivy 이미지 스캔 `HIGH`/`CRITICAL` 0건 검증 | **완료** |
| **Phase 3** | `infra/terraform-iac` | Solid Cloud IaC (`terraform/`), 계층별 UFW 격리, 커스텀 Rego 정책(`policies/*.rego`), `fmt`/`validate`/`trivy config` 통과 | **완료** |
| **Phase 4** | `feat/ops-automation` | Ansible 4노드 무개입 자동 프로비저닝(`lb01` TLS/LB, `web01`/`web02` 이중화, `data01` DB·Redis·SeaweedFS·Prometheus·Grafana, 자동 백업/복구) | **완료** |
| **Phase 5** | `ci/devsecops-pipeline` | GitHub Actions DevSecOps 파이프라인 (`terraform fmt/validate`, Trivy Rego PaC, `gitleaks` 시크릿 스캔) 구축 | **완료** |
| **Phase 6** | `test/k6-verification` · `docs/incident-scenarios` | k6 부하/페일오버 테스트, 백업·복구 RPO/RTO 실측, S1 웹 노드 장애 및 S4 더미 토큰 유출·Rate Limit 대응 포스트모템 | **완료** |
| **Phase 7** | `docs/final-report` · `docs/report-polish` | 최종 보고서(`docs/REPORT.md`·`REPORT.pdf`), `README.md`, `ai-log.md`, `THIRD_PARTY.md` 정합성 마감 및 제출물 최종 검수 | **완료** |
