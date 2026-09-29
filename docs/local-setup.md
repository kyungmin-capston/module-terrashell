# 로컬 환경 셋업 — Terraform으로 EC2 블루그린 인프라 관리하기

> `service-kyungmin-backend`, `service-kyungmin-frontend` 등 `module-terrashell`을 사용하는 서비스 리포지토리의 `infra/`를 새 컴퓨터에서 다루기 위해 필요한 도구 설치부터 `terraform apply`, GitHub Actions 연동까지의 전체 절차. `docs/docs.md`(설계 문서)의 9장을 실제로 손으로 밟아본 결과를 바탕으로 정리했다.

---

## 1. 필요한 도구

| 도구 | 용도 |
|---|---|
| Terraform (>= 1.10.0) | `infra/` 적용 |
| AWS CLI v2 | terraform의 AWS 인증, SSM 명령 실행 |
| Session Manager Plugin | `aws ssm start-session`으로 EC2에 SSH 없이 접속 |
| GitHub CLI (`gh`) | repo secrets/variables 등록, Actions 실행 확인 |
| (모듈이 SSH 소스를 참조하는 경우) SSH 키 | private 모듈 git clone |

Windows에서는 전부 `winget`으로 설치된다.

```powershell
winget install --id Hashicorp.Terraform -e --source winget --accept-source-agreements --accept-package-agreements
winget install --id Amazon.AWSCLI -e --source winget --accept-source-agreements --accept-package-agreements
winget install --id Amazon.SessionManagerPlugin -e --source winget --accept-source-agreements --accept-package-agreements
winget install --id GitHub.cli -e --source winget --accept-source-agreements --accept-package-agreements
```

설치 직후엔 현재 열려있는 터미널의 `PATH`에 반영이 안 되어 있다. **터미널을 재시작**하거나, 확인만 급하면:

```powershell
$env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path","User")
```

각 설치 확인:

```powershell
terraform -version
aws --version
session-manager-plugin
gh --version
```

---

## 2. 인증 설정

### 2.1 AWS 자격증명

```powershell
aws configure
```

- `AWS Access Key ID` / `AWS Secret Access Key`: terraform apply, SSM 명령을 실행할 IAM 사용자 키
- `Default region name`: `ap-northeast-2`
- `Default output format`: `json`

확인:

```powershell
aws sts get-caller-identity
```

### 2.2 GitHub CLI 로그인

```powershell
gh auth login
```

`GitHub.com` → `HTTPS` → `Login with a web browser` 순서로 선택, 브라우저에서 one-time code 입력.

### 2.3 (모듈이 SSH 소스를 참조할 때만) SSH 키

`module "xxx" { source = "git::ssh://git@github.com/..." }` 형태로 private 저장소를 SSH로 참조하는 경우에만 필요하다 (`module-terrashell`은 HTTPS라 불필요. 다른 프로젝트, 예: `service-backoffice-web`의 ECS 모듈에서 필요할 수 있음).

```powershell
New-Item -ItemType Directory -Force -Path "$env:USERPROFILE\.ssh"
ssh-keygen -t ed25519 -C "<이메일>" -f "$env:USERPROFILE\.ssh\id_ed25519"
ssh-keyscan.exe github.com | Out-File -Encoding utf8 -Append "$env:USERPROFILE\.ssh\known_hosts"
Get-Content "$env:USERPROFILE\.ssh\id_ed25519.pub"
```

출력된 공개키를 GitHub → Settings → SSH and GPG keys에 등록. 테스트:

```powershell
ssh -T git@github.com
```

`Host key verification failed`가 뜨면 `known_hosts`에 github.com이 없는 것이고, `Permission denied (publickey)`가 뜨면 공개키 등록이 안 된 것이다.

---

## 3. `terraform init`

서비스 리포지토리의 `infra/` 안에서:

```powershell
cd <repo>\infra
terraform init -backend-config="backend.hcl"
```

**주의할 점 두 가지 (실제로 겪은 문제):**

1. **`-backend-config` 값에 따옴표를 꼭 붙일 것.** PowerShell에서 `-backend-config=backend.hcl`처럼 따옴표 없이 쓰면 인자가 이상하게 쪼개져서 `Error: No positional arguments are expected`가 뜬다. 반드시 `-backend-config="backend.hcl"` 형태로.
2. **`-backend-config` 없이 그냥 `terraform init`만 실행하면 안 된다.** `main.tf`의 `backend "s3" {}`가 비어있는 파셜 설정이라, 값을 안 주면 terraform이 `bucket`, `key` 같은 값을 하나씩 대화형으로 물어본다. 이 프롬프트에 걸리면 `Ctrl+C`로 취소하고 `-backend-config="backend.hcl"`로 다시 실행.

`backend.hcl`은 왜 따로 있나: S3 backend 설정(`bucket`/`key`/`region`)은 state를 읽기 전에 필요한 값이라 `var.xxx` 입력변수를 못 쓴다. 그래서 `main.tf`엔 빈 `backend "s3" {}`만 두고, 실제 값은 `-backend-config`로 `init` 시점에 주입한다. `key`(상태 파일 경로)는 서비스마다 달라야 같은 S3 버킷을 공유해도 서로 state를 덮어쓰지 않는다 (`kyungmin-backend/terraform.tfstate` vs `kyungmin-frontend/terraform.tfstate`).

모듈 소스(`?ref=vX.Y.Z`)를 바꾼 뒤에는 `-upgrade`를 추가로 붙여야 새 버전을 받는다:

```powershell
terraform init -backend-config="backend.hcl" -upgrade
```

---

## 4. `terraform plan` / `apply`

```powershell
terraform plan
terraform apply
```

`apply`는 실제 AWS 리소스(EC2, EIP, IAM, 보안그룹, ECR)를 만드는 과금/되돌리기 어려운 작업이다. `plan` 결과를 꼭 읽고, 의도한 리소스만 add/change/destroy 되는지 확인한 뒤 `yes`.

완료되면:

```powershell
terraform output
```

로 `host_instance_id`, `host_public_ip`, `<service>_ecr_repository_url` 등을 확인한다.

---

## 5. GitHub Actions 연동

`terraform apply` 출력값을 CI가 쓸 수 있도록 등록한다.

```powershell
gh variable set HOST_INSTANCE_ID --repo <org>/<repo> --body "i-xxxxxxxxxxxxxxxxx"

# AWS 키는 로컬 aws configure 값을 그대로 재사용 (채팅/터미널에 값 직접 노출 없이)
gh secret set AWS_ACCESS_KEY_ID --repo <org>/<repo> --body (aws configure get aws_access_key_id)
gh secret set AWS_SECRET_ACCESS_KEY --repo <org>/<repo> --body (aws configure get aws_secret_access_key)
```

서비스별 런타임/빌드타임 설정(`BACKEND_ENV`, `FRONTEND_ENV` 등)도 이때 같이 등록한다. 형식은 `KEY=VALUE` 줄바꿈 구분이며, 각 리포지토리 워크플로우가 어떻게 쓰는지는 해당 리포지토리의 `.github/workflows/build-dev.yml` 참고. 구체적으로 어떤 키가 들어가는지는 5.1/5.2 참고.

### 5.1 `BACKEND_ENV` (service-kyungmin-backend, 런타임 — 호스트 `.env`로 풀림)

```
SPRING_DATASOURCE_URL=jdbc:postgresql://<DB 호스트>:5432/kyungmin
SPRING_DATASOURCE_USERNAME=<DB 사용자>
SPRING_DATASOURCE_PASSWORD=<DB 비밀번호>
SPRING_JPA_SHOW_SQL=false
S3_ACCESSKEY=<infra/storage.tf의 backend_app IAM 사용자 액세스 키>
S3_SECRETKEY=<위 사용자 시크릿 키>
S3_BUCKET=<terraform output images_bucket_name>
CORS_ALLOWED_ORIGINS=http://<frontend host_public_ip>
```

- `S3_ACCESSKEY`/`S3_SECRETKEY`는 `service-kyungmin-backend/infra`에서 `terraform output -raw backend_app_access_key_id`, `terraform output -raw backend_app_secret_access_key`로 조회.
- `CORS_ALLOWED_ORIGINS`는 콤마로 여러 개(도메인 생기면 IP 대신 도메인으로 교체) 가능.
- Spring이 `application.yml`의 `s3:`/`cors:` 블록을 이 환경변수들로 덮어쓴다 (관례: `spring.datasource.url` → `SPRING_DATASOURCE_URL`처럼 relaxed binding).

### 5.2 `FRONTEND_ENV` (service-kyungmin-frontend, 빌드타임 — CI에서 `app/.env.production`으로 풀림, 호스트엔 안 남음)

```
VITE_API_BASE_URL=http://<backend host_public_ip>
VITE_KAKAO_MAP_API_KEY=<카카오 디벨로퍼스 JavaScript 키>
# 선택
VITE_GOOGLE_MAPS_API_KEY=<카카오 키 없을 때 대체>
VITE_WALK_MOCK=true   # 산책 GPS 시뮬레이션(로컬/데모용)
```

- `VITE_API_BASE_URL`은 backend의 `terraform output -raw host_public_ip`.
- `VITE_KAKAO_MAP_API_KEY` 등록 후 카카오 디벨로퍼스 콘솔 → 해당 앱 → 플랫폼 → Web에 **frontend의 `host_public_ip`를 도메인으로 등록**해야 지도가 뜬다 (`http://<ip>` 형식).
- Vite는 빌드 시점에 값을 번들에 박아넣으므로, 값이 바뀌면 반드시 재배포(dev push)해야 반영된다 — 호스트에 저장된 값을 수정해서 될 문제가 아님.

확인:

```powershell
gh variable list --repo <org>/<repo>
gh secret list --repo <org>/<repo>
```

**중요**: `terraform apply -replace`로 인스턴스를 재생성하면 `host_instance_id`가 바뀐다 (IP는 EIP가 그대로 붙기 때문에 안 바뀜). 재생성했다면 `HOST_INSTANCE_ID` variable도 반드시 새 값으로 갱신할 것 — 안 그러면 CI의 SSM 배포 스텝이 `InvalidInstanceId ... Instances not in a valid state for account` 에러로 실패한다 (이미 없어진 옛날 인스턴스 ID를 계속 참조하는 상태).

---

## 6. `.env` 값을 잊어버렸을 때 (GitHub Secrets 복구)

GitHub Secrets는 **한번 저장하면 값을 다시 조회할 수 없다** (UI/API/`gh` 전부 write-only). 하지만 배포 워크플로우가 `BACKEND_ENV`/`FRONTEND_ENV`를 런타임에 EC2 호스트의 `/opt/app/<service>/.env`로 평문 저장해두는 경우(backend가 이 방식), 실행 중인 인스턴스에서 직접 확인할 수 있다.

```powershell
aws ssm start-session --target <instance_id>
```

접속되면 세션 안에서:

```bash
sudo cat /opt/app/<service>/.env
```

내용을 확인/수정한 뒤 다시 GitHub Secret에 덮어쓰면 된다. (frontend처럼 빌드타임에만 쓰고 호스트에 남기지 않는 값은 이 방법으로 복구 불가 — 별도로 기록해둘 것.)

---

## 7. 알려진 이슈

### 7.1 IMDSv2 강제로 인한 ECR 로그인 실패 (v1.0.1 이하)

증상: SSM 배포 로그에 아래가 뜬다.

```
aws: [ERROR]: Invalid endpoint: https://api.ecr..amazonaws.com
Error: Cannot perform an interactive login from a non TTY device
```

원인: `deploy.sh`(v1.0.1 이하)가 ECR 리전을 EC2 메타데이터(`curl http://169.254.169.254/...`)에서 토큰 없이 조회하는데, 계정/인스턴스가 IMDSv2를 강제하면 401이 떨어져 `REGION`이 빈 문자열이 되고 ECR 엔드포인트가 `ecr..amazonaws.com`처럼 깨진다.

**대상 인스턴스가 이 문제를 겪는지는 개별적이다** — 같은 계정이라도 인스턴스가 생성된 시점/설정에 따라 IMDSv1이 아직 허용되는 인스턴스와 안 되는 인스턴스가 섞여 있을 수 있다. 신규 인스턴스일수록 걸릴 확률이 높다.

해결: `modules/host`, `modules/service` 소스를 `v1.1.0` 이상으로 올린 뒤(레지스트리 주소에서 리전을 직접 파싱하도록 수정됨), 이미 떠 있는 인스턴스는 `terraform apply -replace="module.host.aws_instance.this"`로 재생성해야 고쳐진 `deploy.sh`가 반영된다 (`user_data`는 최초 부팅 시에만 적용되므로, 소스 버전만 올리고 `apply`해도 이미 실행 중인 인스턴스엔 반영 안 됨).

> 이미 떠 있는 운영 인스턴스의 `/opt/app/deploy.sh`를 SSM으로 직접 덮어쓰는 방식은 배포 파이프라인을 우회하는 수동 패치라 권장하지 않는다. 정식 경로는 위처럼 모듈 버전을 올리고 `-replace`로 재생성하는 것.

### 7.2 `session-manager-plugin`이 없다는 에러

```
aws: [ERROR]: SessionManagerPlugin is not found.
```

1장의 `Amazon.SessionManagerPlugin` 설치 + 터미널 재시작으로 해결.

### 7.3 CORS (서비스가 서로 다른 EC2 인스턴스로 분리된 경우)

프론트엔드와 백엔드를 같은 호스트가 아니라 **서로 다른 EC2 인스턴스**로 분리하면(= nginx 라우팅 충돌을 피하기 위해 각 서비스가 자기 host 모듈을 따로 apply), 브라우저 기준으로 서로 다른 origin이 된다. 백엔드에 `CORS_ALLOWED_ORIGINS` 같은 환경변수로 프론트엔드 IP/도메인을 허용해주지 않으면 브라우저에서 API 호출이 막힌다. 이 설정은 `module-terrashell`이 아니라 각 서비스 애플리케이션 코드(예: Spring `WebMvcConfigurer`) 쪽에서 처리한다.

---

## 8. 전체 순서 요약 (새 서비스 인스턴스를 처음 만들 때)

1. 1~2장: 도구 설치 + 인증
2. 서비스 리포지토리에 `infra/` 작성 (`main.tf`, `host.tf`, `service.tf`, `variables.tf`, `outputs.tf`, `backend.hcl` — 기존 서비스의 `infra/`를 참고해서 `key`만 서비스별로 바꾸면 됨). 모듈 `source`의 `ref=`는 **최신 태그**를 쓸 것 (7.1 참고).
3. `terraform init -backend-config="backend.hcl"`
4. `terraform plan` 확인 → `terraform apply`
5. `terraform output`으로 `host_instance_id` 등 확인
6. 5장: GitHub Actions secrets/variables 등록
7. `dev` 브랜치 push → Actions 탭에서 배포 확인
8. 필요 시 6장으로 `.env` 값 복구, 7장의 알려진 이슈 체크
