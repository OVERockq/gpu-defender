# GPU Defender (gpu-guard)

Ubuntu 기반 GPU 부정사용 탐지/대응 도구입니다.

## 유지되는 핵심 기능
- 윈도우 평균 기준 탐지: `SM 평균 >= 90` 그리고 `Tensor 평균 < 5`.
- PyTorch/GDAL 계열 프로세스 보호(강제 종료 제외).
- incident 로그 저장.
- 설치 시 1회 리포트 실행.
- systemd timer 기반 일일 정기 리포트 (`REPORT_ENABLED`, `REPORT_TIME`).

## 리팩토링 포인트
- 공통 유틸 분리: `scripts/gpu-guard-lib.sh`
- 기능 단위 함수 분리: 설정 파싱/검증, 샘플링, 판정, 조치, 리포트, webhook 전송, utilization guard.
- 입력값 검증 강화(숫자 범위, HH:MM).
- bash 안전 옵션 적용(`set -euo pipefail`) 및 quote 누락 제거.

## 신규 옵션 기능: Utilization Guard (기본 ON)
운영 정책 기준 평균 GPU 사용률 이탈 시 별도 경고를 보냅니다.
기존 부정사용 탐지/kill 로직과 독립적으로 동작합니다.

### 설정 키
`configs/gpu-guard.conf.example` 참고.
- `UTIL_GUARD_ENABLED=1`
- `UTIL_GUARD_SCOPE=daily|rolling`
- `UTIL_GUARD_TARGET_SM=40`
- `UTIL_GUARD_MIN_SM=30`
- `UTIL_GUARD_MAX_SM=95`
- `UTIL_GUARD_WINDOW_MIN=1440`
- `UTIL_GUARD_ALERT_COOLDOWN_MIN=180`
- `UTIL_GUARD_WEBHOOK_URL=""` (fallback: ALERT → REPORT)

### 알림 쿨다운
- 경고 타입(low/high) 별로 마지막 전송 시각을 상태 파일에 저장하고,
- `UTIL_GUARD_ALERT_COOLDOWN_MIN` 이내 중복 전송 방지.

## 설치
```bash
sudo bash scripts/install.sh
```

## 수동 실행
```bash
sudo /usr/local/bin/gpu-guard.sh --once
sudo /usr/local/bin/gpu-guard-report.sh
```

## 테스트/드라이런 팁
테스트를 위해 mock 입력 파일을 사용할 수 있습니다.
- `GPU_GUARD_MOCK_CSV=/path/to/mock_gpu.csv`
- `GPU_GUARD_MOCK_APPS=/path/to/mock_apps.csv`
- `GPU_GUARD_MOCK_TENSOR_AVG=2`

## 파일 구조
- `scripts/gpu-guard.sh`: 모니터링/판정/조치
- `scripts/gpu-guard-report.sh`: 리포트 + utilization guard
- `scripts/gpu-guard-lib.sh`: 공통 유틸/검증/로그/incident
- `scripts/install.sh`: 설치 및 systemd 등록
- `configs/gpu-guard.conf.example`: 설정 예시
- `systemd/*.service`, `systemd/*.timer`: 유닛 파일

