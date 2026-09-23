# module-terrashell 설계 플랜 (EC2 프리티어 버전)

> 작성일: 2026-09-20
> 전제: **ECS/ALB/CodeDeploy 사용 안 함.** AWS 프리티어 범위 안에서, EC2 인스턴스 1대로 최대한 단순하게 블루그린 무중단 배포를 구현하고, `module-terrashell`로 모듈화해서 `service-kyungmin-backend`, `service-kyungmin-frontend`(웹 버전 나오면)에서 재사용한다.

---

## 1. 왜 이 구조인가 (제약조건 정리)

- **프리티어**: t2/t3.micro 750시간/월 무료 = 사실상 인스턴스 1대를 상시 운영할 수 있는 정도. ALB는 프리티어 대상이 아니라 시간당 과금이 붙으므로 **쓰지 않는다.**
- **최대한 간단하게**: ECS 클러스터, 태스크 정의, CodeDeploy 앱/배포그룹처럼 맞물려야 하는 리소스가 많은 구조 대신, **EC2 1대 + Docker + Nginx**만으로 구성한다.
- **블루그린을 어떻게 무료로 하나**: 로드밸런서 없이, **같은 EC2 인스턴스 안에서 컨테이너를 blue/green 두 개 포트로 띄우고 Nginx가 바라보는 업스트림 포트만 바꿔치기**하는 방식(포트 스위칭)으로 무중단 배포를 구현한다. 새 컨테이너 헬스체크 통과 → Nginx reload(무중단) → 이전 컨테이너 종료 순서라서 실제로 다운타임이 없다.
- **`service-backoffice-web`에서 가져올 것**: GitHub Actions 워크플로우 3분할 패턴(dev push / main push+semantic-release / release published 시 배포), ECR 이미지 태깅 전략, `organization/layer/domain/application` 네이밍 컨벤션. **가져오지 않는 것**: ECS 관련 리소스 전부(taskdef, ALB, target group, CodeDeploy).

---

## 2. 아키텍처 개요

```
                        Route53 (선택)
                              │
                     Elastic IP (고정 IP)
                              │
                 ┌────────────────────────┐
                 │   EC2 t3.micro (1대)    │
                 │  Amazon Linux 2023      │
                 │                         │
                 │  Nginx (80/443)         │
                 │   ├─ /api  → backend  ──┼─→ upstream: 127.0.0.1:{blue|green 포트}
                 │   └─ /     → frontend ──┼─→ upstream: 127.0.0.1:{blue|green 포트}
                 │                         │
                 │  Docker                 │
                 │   backend-blue  :8081   │
                 │   backend-green :8082   │  (둘 중 하나만 활성 트래픽을 받음)
                 │   frontend-blue :8091   │
                 │   frontend-green:8092   │  (프론트 웹 버전 나오면 추가)
                 │                         │
                 │  SSM Agent (사전 설치)  │  ← GitHub Actions가 SSH 키 없이 배포 명령 전달
                 └────────────────────────┘
                              │
                    ECR (서비스별 리포지토리)
```

- 백엔드/프론트엔드 모두 **같은 EC2 1대**를 공유한다 (프리티어 유지가 목적이므로 서비스마다 인스턴스를 따로 두지 않음).
- 인스턴스 접속은 **SSH 키 대신 AWS SSM Session Manager / `send-command`**를 사용한다 → 22번 포트를 열 필요가 없고, GitHub Actions에 SSH 프라이빗 키를 저장할 필요도 없다 (AWS 자격증명만 있으면 됨).
- 이미지 저장은 ECR을 그대로 사용 (프리티어 12개월간 500MB 무료, 이후에도 비용이 매우 작음).

---

## 3. 무중단 배포(블루그린) 동작 방식

인스턴스에 서비스별로 다음 상태 파일을 둔다: `/opt/app/<service>/active_color` (`blue` 또는 `green`).

배포 스크립트(`deploy.sh <service> <image> <port_blue> <port_green> <health_path>`)가 인스턴스 위에서 실행되며 흐름은 다음과 같다:

1. `active_color` 파일을 읽어 현재 활성 색상 확인 (없으면 `blue`가 기본).
2. `NEW_COLOR` = 반대 색상, `NEW_PORT` = 그 색상에 해당하는 포트.
3. ECR에서 새 이미지를 pull.
4. `docker run -d --name <service>-$NEW_COLOR -p $NEW_PORT:<container_port> ...` 로 새 컨테이너 기동.
5. `NEW_PORT`로 헬스체크 (`curl -f http://localhost:$NEW_PORT<health_path>`) 를 N회 재시도.
   - 실패 시: 새 컨테이너 제거하고 배포 실패로 종료 (기존 컨테이너는 그대로 서비스 중 → **다운타임 없이 안전하게 실패**).
6. 성공 시: `/etc/nginx/conf.d/<service>.conf`의 upstream 포트를 `NEW_PORT`로 바꾸고 `nginx -s reload` (graceful reload, 연결 끊김 없음).
7. 잠깐의 drain 대기 후, 이전 색상 컨테이너 `docker stop && docker rm`.
8. `active_color` 파일을 `NEW_COLOR`로 갱신.

이 스크립트 자체는 `module-terrashell`이 배포하는 **정적 파일(템플릿)**로 관리하고, EC2 부팅 시 user_data로 설치한다. 서비스별 CI는 이 스크립트를 SSM으로 호출만 하면 된다.

---

## 4. `module-terrashell` 리포지토리 구조 (제안)

```
module-terrashell/
├── modules/
│   ├── host/                        # EC2 공용 호스트 (전체 프로젝트에서 딱 1번만 apply)
│   │   ├── main.tf                  # aws_instance (t3.micro), user_data
│   │   ├── security-group.tf        # 80/443만 오픈, 22는 열지 않음(SSM 사용)
│   │   ├── iam.tf                   # SSM + ECR ReadOnly 권한의 instance profile
│   │   ├── eip.tf                   # Elastic IP
│   │   ├── variables.tf / outputs.tf   # instance_id, public_ip, security_group_id 등 출력
│   │   └── templates/
│   │       ├── user-data.sh.tftpl   # docker, docker compose, nginx 설치 + deploy.sh 배치
│   │       └── deploy.sh            # 위 3장의 블루그린 스위치 스크립트
│   │
│   └── service/                     # 서비스별로 반복 적용 (backend, frontend 각각 1번씩)
│       ├── ecr.tf                   # aws_ecr_repository + lifecycle policy
│       ├── nginx-vhost.tf           # aws_ssm_document 또는 null_resource+SSM으로 vhost 파일 최초 1회 생성
│       ├── route53.tf               # (선택) 서브도메인 A레코드 → host의 EIP
│       ├── variables.tf             # service_name, container_port, subdomain, blue_port, green_port, health_path
│       └── outputs.tf               # ecr_repository_url, blue_port, green_port
│
├── examples/
│   └── kyungmin/                    # host 1개 + service 2개(backend, frontend)를 조합한 참고용 루트 구성 예시
├── scripts/
│   └── deploy.sh                    # host/templates/deploy.sh 원본 (버전관리 목적, host 모듈이 참조)
├── .github/workflows/terraform-ci.yml   # fmt/validate만 (apply는 안 함)
├── docs/docs.md
└── README.md
```

### 4.1 `modules/host` 핵심 리소스

- `aws_instance`: `t3.micro`(프리티어), Amazon Linux 2023 AMI(SSM 에이전트 기본 탑재), `user_data`로 Docker/Nginx 설치 + `deploy.sh` 배치.
- `aws_security_group`: 인바운드 80/443만 `0.0.0.0/0`, 나머지는 SSM으로 처리하므로 22 불필요.
- `aws_iam_role` + `aws_iam_instance_profile`: `AmazonSSMManagedInstanceCore`(SSM 원격 명령용) + `AmazonEC2ContainerRegistryReadOnly`(인스턴스가 직접 ECR pull) 정책 연결.
- `aws_eip`: 고정 퍼블릭 IP (인스턴스에 붙어있는 동안은 무료).

### 4.2 `modules/service` 핵심 리소스

- `aws_ecr_repository` + lifecycle policy (미태그 7일 만료, 최근 10개만 보관 — 원본 `service-backoffice-web` 패턴 재사용).
- Nginx vhost 최초 생성: 인스턴스가 이미 떠 있는 상태에서 서비스가 나중에 추가될 수 있으므로, `null_resource`의 `provisioner` 대신 **`aws_ssm_document` + `aws_ssm_association`** 또는 CI 첫 배포 시 `deploy.sh`가 vhost 파일이 없으면 생성하도록 스크립트에서 idempotent하게 처리 (권장 — Terraform provisioner보다 안정적).
- `aws_route53_record` (선택, 도메인이 있을 때만): `api.<domain>` → backend, `<domain>`/`www` → frontend.

### 4.3 모듈 간 의존성 처리 (host를 누가 만들고 service는 어떻게 참조하나)

호스트는 딱 1번만 만들어야 하므로, **`service-kyungmin-backend/infra`가 host + 자기 자신의 service를 함께 생성**한다 (최초 적용 주체). 이후 `service-kyungmin-frontend/infra`는 host를 새로 만들지 않고, backend의 Terraform state를 `terraform_remote_state`로 참조해서 같은 인스턴스에 자신의 `service` 모듈만 추가한다.

```hcl
# service-kyungmin-frontend/infra/main.tf
data "terraform_remote_state" "backend_host" {
  backend = "s3"
  config = {
    bucket = "kyungmin-tfstate-ap-northeast-2"   # backend infra와 동일한 상태 저장 버킷
    key    = "kyungmin-backend/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

module "frontend_service" {
  source                = "git::https://github.com/kyungmin-capston/module-terrashell.git//modules/service?ref=v1.0.0"
  service_name          = "frontend"
  host_instance_id       = data.terraform_remote_state.backend_host.outputs.instance_id
  host_security_group_id = data.terraform_remote_state.backend_host.outputs.security_group_id
  container_port         = 80
  blue_port               = 8091
  green_port              = 8092
  health_path             = "/"
}
```

> 이렇게 하면 host의 생명주기는 backend 리포지토리가 소유하고, frontend는 그 위에 얹히는 구조가 되어 실수로 host를 두 번 만드는 일이 없다. 나중에 서비스가 더 늘어나면 같은 패턴으로 계속 얹으면 된다.

---

## 5. `service-kyungmin-backend`에 적용할 구조

```
service-kyungmin-backend/
├── .github/workflows/
│   ├── build.deploy.dev.yml   # dev push -> Gradle build -> Docker build/push(ECR) -> SSM send-command로 deploy.sh 실행
│   ├── build.prod.yml         # main push -> semantic-release(버전 태깅) -> ECR push
│   └── deploy.prod.yml        # release published -> SSM send-command로 deploy.sh 실행
├── docker/
│   └── Dockerfile             # multi-stage: gradle build -> eclipse-temurin:21-jre-alpine 런타임
├── infra/
│   ├── main.tf                 # provider + backend "s3" {}
│   ├── host.tf                 # module "host" { source = ".../module-terrashell//modules/host?ref=v1.0.0" ... }
│   ├── service.tf              # module "backend_service" { source = ".../modules/service?ref=v1.0.0" ... }
│   ├── variables.tf
│   └── outputs.tf               # instance_id, security_group_id (frontend가 remote_state로 가져다 씀), ecr_repository_url
└── build.gradle ...
```

### 5.1 GitHub Actions 배포 스텝 핵심 (SSM 기반, ECS 관련 스텝 전부 제거)

```yaml
- name: Configure AWS credentials
  uses: aws-actions/configure-aws-credentials@v2
  with:
    aws-access-key-id: ${{ secrets.AWS_ACCESS_KEY_ID }}
    aws-secret-access-key: ${{ secrets.AWS_SECRET_ACCESS_KEY }}
    aws-region: ap-northeast-2

- name: Build & push image to ECR
  run: |
    docker build -t $ECR_URI:$TAG -f docker/Dockerfile .
    docker push $ECR_URI:$TAG

- name: Deploy via SSM
  run: |
    aws ssm send-command \
      --instance-ids "${{ vars.HOST_INSTANCE_ID }}" \
      --document-name "AWS-RunShellScript" \
      --parameters commands="/opt/app/deploy.sh backend $ECR_URI:$TAG 8081 8082 /actuator/health" \
      --comment "deploy backend $TAG"
```

- `HOST_INSTANCE_ID`는 Terraform output을 GitHub 환경변수(vars)로 등록해 사용.
- 헬스체크 경로는 Spring Boot Actuator 도입을 전제로 `/actuator/health` 권장 (없으면 임의 200 응답 엔드포인트라도 하나 필요).

---

## 6. `service-kyungmin-frontend` (웹 버전 확정 후 적용)

현재는 순수 React Native 모바일 앱이라 이번 단계 제외. 웹 버전이 나오면:

- 정적 빌드 + Nginx 컨테이너, 또는 Next.js 등 SSR 서버 컨테이너 중 방식만 정하면 `modules/service`를 그대로 재사용해서 5장과 동일한 구조로 적용.
- 같은 EC2 호스트에 얹히므로 인스턴스를 새로 만들 필요 없음 (4.3 참고).
- 모바일 앱(스토어 배포, OTA)은 이 인프라와 무관한 별도 파이프라인.

---

## 7. 적용 순서 (로드맵)

1. `module-terrashell`에 `modules/host`, `modules/service` 작성 + `deploy.sh` 스크립트 작성/테스트 (로컬 EC2 하나로 수동 검증).
2. `terraform fmt/validate` CI 추가 후 `v0.1.0` 태그.
3. `service-kyungmin-backend/infra`에서 `host` + `backend service` 모듈 적용 (최초 `terraform apply`).
4. Dockerfile 작성 (Gradle multi-stage), `docker build` 로컬 테스트.
5. GitHub Actions 3종 워크플로우 작성 (SSH/ECS 관련 로직 제거, ECR push + SSM 배포로 교체).
6. dev 환경에서 첫 배포 → 인스턴스에 SSM 접속(`aws ssm start-session`)해서 `docker ps`로 blue/green 전환 확인, Nginx reload 로그 확인.
7. main 브랜치 → semantic-release → GitHub Release → prod 배포 검증 (헬스체크 실패 시 자동 롤백되는지도 의도적으로 실패시켜 확인).
8. 프론트엔드 웹 버전 확정되면 `frontend service` 모듈 추가.

---

## 8. 확인이 필요한 미결 사항

- [ ] 리전은 `ap-northeast-2`(서울)로 고정할지 확인 — 프리티어는 리전 무관 750시간이지만 대상 리전 지정은 필요.
- [ ] 도메인을 보유 중인지 (Route53 A레코드용). 없으면 당분간 **EIP를 그대로 접속 주소로 사용**해도 무방.
- [ ] Terraform state 저장용 S3 버킷(+ 락 방식: S3 native locking 또는 DynamoDB) 신규 생성 필요.
- [ ] GitHub Actions 인증: 장기 Access Key vs OIDC + IAM Role. 프리티어/개인 프로젝트 규모면 Access Key로 시작해도 무방하나, 노출 위험을 줄이려면 OIDC 권장.
- [ ] Spring Boot에 Actuator 의존성을 추가해서 `/actuator/health`를 헬스체크 엔드포인트로 쓸지, 아니면 별도 `/health` 컨트롤러를 만들지.
- [ ] EBS 볼륨 크기 (프리티어는 30GB까지 gp2/gp3 무료) — Docker 이미지 여러 버전 쌓이는 것 고려해 ECR lifecycle policy와 별개로 인스턴스 로컬 이미지도 정리하는 cron 필요 여부.

---

## 9. 실행 가이드 — 직접 설정해야 하는 것들

`examples/kyungmin/main.tf`를 실제로 `terraform apply`하기 전에 아래 7가지를 순서대로 처리해야 한다. 1번과 2번을 안 하면 `terraform init` 단계에서부터 막힌다.

### 9.1 Terraform state용 S3 버킷 생성 (최초 1회, 프로젝트 전체 공용)

state는 이 코드로 만들 수 없다 (그 코드를 실행하려면 이미 backend가 있어야 하는 순환 문제) → 콘솔이나 CLI로 미리 만든다.

```bash
aws s3api create-bucket \
  --bucket kyungmin-tfstate-ap-northeast-2 \
  --region ap-northeast-2 \
  --create-bucket-configuration LocationConstraint=ap-northeast-2

aws s3api put-bucket-versioning \
  --bucket kyungmin-tfstate-ap-northeast-2 \
  --versioning-configuration Status=Enabled

aws s3api put-public-access-block \
  --bucket kyungmin-tfstate-ap-northeast-2 \
  --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
```

버킷은 서비스마다 새로 만들 필요 없음 — `key`만 다르게 줘서 같은 버킷 안에 상태 파일을 분리한다 (`kyungmin-backend/terraform.tfstate`, `kyungmin-frontend/terraform.tfstate`). 락은 별도 DynamoDB 테이블 없이 Terraform 1.10+의 S3 native locking을 쓰면 충분하다.

`service-kyungmin-backend/infra/backend.hcl` 같은 파일로 backend 설정을 분리해두고:

```hcl
bucket       = "kyungmin-tfstate-ap-northeast-2"
key          = "kyungmin-backend/terraform.tfstate"
region       = "ap-northeast-2"
use_lockfile = true
```

적용은:

```bash
terraform init -backend-config=backend.hcl
```

### 9.2 `module-terrashell` 첫 릴리즈 태깅

지금은 리포지토리를 커밋도 안 했고 태그도 없어서 `source = "...?ref=v0.1.0"`이 가리키는 버전이 실제로 존재하지 않는다.

```bash
cd module-terrashell
git add .
git commit -m "feat: add host/service terraform modules for blue-green EC2 deploy"
git push origin main
```

`release.yml`이 돌면서 `semantic-release`가 태그를 만드는데, **semantic-release는 첫 릴리즈를 기본적으로 `v1.0.0`으로 매긴다** (`v0.1.0`이 아님 — commit-analyzer 기본 프리셋은 최초 릴리즈 버전을 커밋 타입과 무관하게 1.0.0으로 시작함). 따라서:

- GitHub Actions의 Release 워크플로우 실행 결과(Releases 탭 또는 `git tag` / `git fetch --tags && git tag`)에서 실제로 만들어진 태그를 확인하고,
- `examples/kyungmin/main.tf`, `README.md` 등에 남아있는 `?ref=v0.1.0`을 실제 태그(`v1.0.0`)로 맞춰서 고쳐야 한다.
- 이후 `service-kyungmin-backend/infra`를 만들 때도 이 실제 태그를 `source`에 그대로 사용한다.

### 9.3 AWS 자격증명

로컬에서 `terraform apply`를 실행할 사람의 머신에 자격증명이 있어야 한다:

```bash
aws configure
# AWS Access Key ID / Secret / region(ap-northeast-2) 입력
```

GitHub Actions에서 배포하려면 리포지토리(`service-kyungmin-backend`)에 시크릿도 등록해야 한다:

```bash
gh secret set AWS_ACCESS_KEY_ID --repo kyungmin-capston/service-kyungmin-backend
gh secret set AWS_SECRET_ACCESS_KEY --repo kyungmin-capston/service-kyungmin-backend
```

(장기 키 대신 OIDC+IAM Role로 가는 게 더 안전하지만, 개인/캡스톤 규모면 Access Key로 시작해도 무방 — 8장 참고.)

### 9.4 기본 VPC/서브넷 확인

`module "host"`에 `vpc_id`/`subnet_id`를 안 넘기면 계정의 기본 VPC를 자동으로 쓴다. 먼저 있는지 확인:

```bash
aws ec2 describe-vpcs --filters Name=is-default,Values=true --region ap-northeast-2
```

결과가 비어 있으면(기본 VPC가 삭제된 계정) 둘 중 하나를 선택:

```bash
# A) 기본 VPC를 다시 만든다 (가장 간단)
aws ec2 create-default-vpc --region ap-northeast-2

# B) 기존 VPC/서브넷 ID를 직접 넘긴다
# module "host" { ... vpc_id = "vpc-xxxx", subnet_id = "subnet-xxxx" }
```

### 9.5 (선택) SSH 비상 접속용 키페어

기본은 SSM만으로 접속하므로 필수는 아니다. 그래도 만들고 싶다면:

```bash
aws ec2 create-key-pair --key-name kyungmin-host --query 'KeyMaterial' --output text > kyungmin-host.pem
chmod 400 kyungmin-host.pem
```

그리고 `module "host"`에 `key_name = "kyungmin-host"` 추가. 평소 접속은 SSH가 아니라 이걸로:

```bash
aws ssm start-session --target <instance_id>
```

### 9.6 (선택) 도메인 연결

도메인을 이미 보유하고 있다면:

```bash
aws route53 create-hosted-zone --name kyungmin.example.com --caller-reference $(date +%s)
# 반환된 NS 레코드를 도메인 등록기관(가비아 등)의 네임서버 설정에 등록

aws route53 list-hosted-zones-by-name --dns-name kyungmin.example.com  # zone_id 확인
```

그 다음 `backend_service` 모듈 블록에 추가:

```hcl
module "backend_service" {
  # ...
  create_dns_record = true
  route53_zone_id   = "Z0XXXXXXXXXXXX"
  dns_record_name   = "api.kyungmin.example.com"
  host_public_ip    = module.host.public_ip
}
```

도메인이 아직 없다면 이 단계는 건너뛰고, `terraform apply` 후 나오는 `host_public_ip` 출력값(고정 IP)로 접속하면 된다.

### 9.7 GitHub Actions에 인스턴스 정보 연결

`terraform apply`가 끝나면 출력값을 `service-kyungmin-backend` 리포지토리의 Actions 변수로 등록한다 (CI가 어느 인스턴스에 배포할지 알아야 하므로):

```bash
terraform output -raw host_instance_id
# 출력된 값을 그대로:
gh variable set HOST_INSTANCE_ID --repo kyungmin-capston/service-kyungmin-backend --body "i-0123456789abcdef0"
```

---

### 진행 체크리스트

- [x] 9.1 state용 S3 버킷 생성 (`kyungmin-tfstate-ap-northeast-2`, 버전 관리 + 퍼블릭 액세스 차단)
- [x] 9.2 module-terrashell 커밋/푸시 → 첫 태그 확인(`v1.0.0`) → `ref=` 값 갱신
- [x] 9.3 로컬 AWS 자격증명 + GitHub Secrets 등록
- [x] 9.4 기본 VPC 존재 확인 (`vpc-095e2217aff982560`, 172.31.0.0/16, 서브넷 2a/2b/2c/2d)
- [ ] 9.5 (선택) 키페어 생성
- [ ] 9.6 (선택) 도메인/Route53 연결
- [ ] 9.7 terraform apply 후 `HOST_INSTANCE_ID`를 GitHub Actions 변수로 등록
