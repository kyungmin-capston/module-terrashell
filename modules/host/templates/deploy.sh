#!/usr/bin/env bash
# 단일 EC2 호스트 위에서 blue/green 컨테이너를 스위칭하는 무중단 배포 스크립트.
# GitHub Actions가 SSM send-command로 이 스크립트를 원격 실행한다.
#
# usage: deploy.sh <service> <image> <blue_port> <green_port> <container_port> [health_path] [server_name] [location_path]
#
# /opt/app/<service>/.env 파일이 있으면 컨테이너에 --env-file로 전달한다 (DB 접속정보 등 런타임 설정).
# HEALTH_RETRIES(기본 60회, 2초 간격)로 헬스체크 대기 시간을 조정할 수 있다.
set -euo pipefail

SERVICE=$1
IMAGE=$2
BLUE_PORT=$3
GREEN_PORT=$4
CONTAINER_PORT=$5
HEALTH_PATH=${6:-/}
SERVER_NAME=${7:-_}
LOCATION_PATH=${8:-/}

APP_DIR="/opt/app/${SERVICE}"
STATE_FILE="${APP_DIR}/active_color"
ENV_FILE="${APP_DIR}/.env"
HEALTH_RETRIES=${HEALTH_RETRIES:-60}
NGINX_CONF="/etc/nginx/conf.d/${SERVICE}.conf"

mkdir -p "${APP_DIR}"

CURRENT_COLOR="blue"
if [[ -f "${STATE_FILE}" ]]; then
  CURRENT_COLOR=$(cat "${STATE_FILE}")
fi

if [[ "${CURRENT_COLOR}" == "blue" ]]; then
  NEW_COLOR="green"
  NEW_PORT="${GREEN_PORT}"
else
  NEW_COLOR="blue"
  NEW_PORT="${BLUE_PORT}"
fi

echo "[deploy] ${SERVICE}: ${CURRENT_COLOR} -> ${NEW_COLOR} (port ${NEW_PORT})"

# 1) ECR 로그인 (호스트에 붙은 IAM 인스턴스 프로필 권한 사용)
# region은 레지스트리 주소(<account>.dkr.ecr.<region>.amazonaws.com)에서 꺼낸다.
# AL2023은 IMDSv2가 강제라 토큰 없는 메타데이터 curl은 401로 빈 값이 나온다.
REGISTRY="${IMAGE%%/*}"
REGION=$(echo "${REGISTRY}" | cut -d. -f4)
aws ecr get-login-password --region "${REGION}" | docker login --username AWS --password-stdin "${REGISTRY}"

# 2) 새 색상 컨테이너 기동 (기존 컨테이너는 건드리지 않음 -> 무중단)
ENV_ARGS=()
if [[ -f "${ENV_FILE}" ]]; then
  ENV_ARGS=(--env-file "${ENV_FILE}")
fi

docker pull "${IMAGE}"
docker rm -f "${SERVICE}-${NEW_COLOR}" >/dev/null 2>&1 || true
docker run -d --name "${SERVICE}-${NEW_COLOR}" --restart unless-stopped \
  -p "127.0.0.1:${NEW_PORT}:${CONTAINER_PORT}" \
  "${ENV_ARGS[@]}" \
  "${IMAGE}"

# 3) 헬스체크: 실패하면 새 컨테이너만 정리하고 종료 (기존 컨테이너가 계속 트래픽을 받으므로 안전)
HEALTHY="false"
for i in $(seq 1 "${HEALTH_RETRIES}"); do
  if curl -fs "http://127.0.0.1:${NEW_PORT}${HEALTH_PATH}" >/dev/null; then
    HEALTHY="true"
    break
  fi
  sleep 2
done

if [[ "${HEALTHY}" != "true" ]]; then
  echo "[deploy] health check FAILED, rolling back new container"
  docker logs "${SERVICE}-${NEW_COLOR}" --tail 50 || true
  docker rm -f "${SERVICE}-${NEW_COLOR}" >/dev/null 2>&1 || true
  exit 1
fi
echo "[deploy] health check passed"

# 4) nginx vhost를 새 포트로 (재)생성하고 graceful reload (연결 끊김 없음)
# Let's Encrypt 인증서가 있으면(사전에 certbot certonly --webroot로 1회 발급) HTTPS로,
# 없으면 HTTP-only로 생성한다. 인증서 발급 자체는 이 스크립트가 하지 않는다(수동 1회 작업).
CERT_DIR="/etc/letsencrypt/live/${SERVER_NAME}"

if [[ -f "${CERT_DIR}/fullchain.pem" ]]; then
  cat > "${NGINX_CONF}" <<EOF
server {
    listen 80;
    server_name ${SERVER_NAME};

    location /.well-known/acme-challenge/ {
        root /var/www/certbot;
    }

    location ${LOCATION_PATH} {
        return 301 https://\$host\$request_uri;
    }
}

server {
    listen 443 ssl;
    server_name ${SERVER_NAME};

    ssl_certificate     ${CERT_DIR}/fullchain.pem;
    ssl_certificate_key ${CERT_DIR}/privkey.pem;

    location ${LOCATION_PATH} {
        proxy_pass http://127.0.0.1:${NEW_PORT}/;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
EOF
else
  cat > "${NGINX_CONF}" <<EOF
server {
    listen 80;
    server_name ${SERVER_NAME};

    location /.well-known/acme-challenge/ {
        root /var/www/certbot;
    }

    location ${LOCATION_PATH} {
        proxy_pass http://127.0.0.1:${NEW_PORT}/;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
EOF
fi

nginx -t
systemctl reload nginx

# 5) 커넥션 drain 대기 후 이전 색상 컨테이너 종료
sleep 5
docker stop "${SERVICE}-${CURRENT_COLOR}" >/dev/null 2>&1 || true
docker rm "${SERVICE}-${CURRENT_COLOR}" >/dev/null 2>&1 || true

echo "${NEW_COLOR}" > "${STATE_FILE}"
echo "[deploy] done, active=${NEW_COLOR}"
