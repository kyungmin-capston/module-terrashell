# module-terrashell

EC2 인스턴스 1대 위에서 Docker + Nginx 포트 스위칭으로 블루/그린 무중단 배포를 구현하는 재사용 가능한 Terraform 모듈. AWS 프리티어(t2/t3.micro) 범위 안에서 동작하도록 ALB/ECS/CodeDeploy 없이 설계했다.

설계 배경과 전체 계획은 [docs/docs.md](docs/docs.md) 참고.

## 모듈 구성

- **`modules/host`** — 공유 EC2 호스트 (Docker, Nginx, SSM Agent, `deploy.sh` 설치). 프로젝트당 **딱 1번만** apply한다.
- **`modules/service`** — 서비스별 ECR 리포지토리 + (선택) Route53 A레코드. 서비스마다 반복 적용한다.

## 사용법

```hcl
module "host" {
  source = "git::https://github.com/kyungmin-capston/module-terrashell.git//modules/host?ref=v0.1.0"
  name   = "kyungmin"
}

module "backend_service" {
  source       = "git::https://github.com/kyungmin-capston/module-terrashell.git//modules/service?ref=v0.1.0"
  service_name = "backend"
}
```

두 번째 서비스(예: frontend)는 host를 다시 만들지 않고 첫 번째 서비스의 Terraform state를 `terraform_remote_state`로 참조한다. 전체 예시는 [examples/kyungmin](examples/kyungmin) 참고.

## 배포 (GitHub Actions에서)

인스턴스에는 SSH 대신 SSM으로 접속한다. CI에서는 이미지를 ECR에 push한 다음, 아래처럼 `deploy.sh`를 원격 실행하면 blue/green 컨테이너 전환 + Nginx reload까지 자동으로 처리된다.

```bash
aws ssm send-command \
  --instance-ids "$HOST_INSTANCE_ID" \
  --document-name "AWS-RunShellScript" \
  --parameters commands="/opt/app/deploy.sh backend $ECR_URI:$TAG 8081 8082 8080 /actuator/health"
```

## 버전 관리

`main` 브랜치에 머지되면 `.github/workflows/release.yml`이 [semantic-release](https://semantic-release.gitbook.io/)로 커밋 메시지(Conventional Commits)를 분석해 semver 태그(`vX.Y.Z`)와 GitHub Release, `CHANGELOG.md`를 자동 생성한다. 모듈을 가져다 쓰는 리포지토리는 항상 `?ref=vX.Y.Z`로 특정 버전에 고정해서 참조한다 — 모듈이 바뀌어도 이미 배포된 서비스가 갑자기 영향을 받지 않도록 하기 위함.

커밋 메시지 컨벤션:

- `fix: ...` → patch (v0.1.0 → v0.1.1)
- `feat: ...` → minor (v0.1.0 → v0.2.0)
- `feat!: ...` 또는 본문에 `BREAKING CHANGE:` → major (v0.1.0 → v1.0.0)
