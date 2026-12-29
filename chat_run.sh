#!/usr/bin/env bash
#
# chat_run.sh
# Quarkus Chat - FIAP Observability Lab
#
# Uso:
#   ./chat_run.sh
#

set -Eeuo pipefail

# ==========================================
# CONFIGURACOES
# ==========================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHAT_DIR="${SCRIPT_DIR}/chat"
COMPOSE_FILE="${SCRIPT_DIR}/docker-compose.yml"

SERVICE_NAME="chat"
CONTAINER_NAME="quantum-chat"
HTTP_PORT="8080"

QUARKUS_APP_JAR="${CHAT_DIR}/target/quarkus-app/quarkus-run.jar"

# ==========================================
# FUNCOES
# ==========================================

info()  { echo -e "\033[1;34m[INFO]\033[0m $*"; }
ok()    { echo -e "\033[1;32m[ OK ]\033[0m $*"; }
warn()  { echo -e "\033[1;33m[WARN]\033[0m $*"; }
error() { echo -e "\033[1;31m[ERRO]\033[0m $*" >&2; }

GREEN='\033[0;32m'
NC='\033[0m'

# ==========================================
# VERIFICAR DEPENDENCIAS
# ==========================================

if ! command -v docker >/dev/null 2>&1; then
    error "Docker nao instalado."
    exit 1
fi

if ! docker info >/dev/null 2>&1; then
    error "Docker nao esta ativo ou sem permissao."
    exit 1
fi

if ! docker compose version >/dev/null 2>&1; then
    error "Docker Compose plugin nao disponivel."
    exit 1
fi

if [[ ! -f "$COMPOSE_FILE" ]]; then
    error "Arquivo docker-compose.yml nao encontrado: ${COMPOSE_FILE}"
    exit 1
fi

# ==========================================
# EMPACOTAR QUARKUS (SE NECESSARIO)
# ==========================================

if [[ ! -f "$QUARKUS_APP_JAR" ]]; then
    info "Artefato target/quarkus-app nao encontrado. Executando ./mvnw package..."

    if [[ ! -x "${CHAT_DIR}/mvnw" ]]; then
        error "Maven Wrapper nao encontrado ou sem permissao de execucao: ${CHAT_DIR}/mvnw"
        exit 1
    fi

    (cd "$CHAT_DIR" && ./mvnw package -DskipTests)
    ok "Aplicacao empacotada com sucesso."
fi

# ==========================================
# BUSCAR TOKEN DE RUM DO OPENOBSERVE
# ==========================================

OPENOBSERVE_URL="http://127.0.0.1:5080"
OPENOBSERVE_EMAIL="quantum@fiap.com.br"
OPENOBSERVE_PASSWORD="Fiap@123"
RUM_CLIENT_TOKEN="${RUM_CLIENT_TOKEN:-}"

if [[ -z "$RUM_CLIENT_TOKEN" ]] && command -v curl >/dev/null 2>&1; then
    if curl -fsS --max-time 2 "${OPENOBSERVE_URL}/healthz" >/dev/null 2>&1; then
        RUM_CLIENT_TOKEN="$(curl -fsS --max-time 5 -u "${OPENOBSERVE_EMAIL}:${OPENOBSERVE_PASSWORD}" "${OPENOBSERVE_URL}/api/default/rumtoken" 2>/dev/null \
            | sed -n 's/.*"rum_token":"\([^"]*\)".*/\1/p' || true)"
        if [[ -n "$RUM_CLIENT_TOKEN" ]]; then
            ok "Token de RUM obtido automaticamente do OpenObserve."
        else
            warn "Nao foi possivel obter o token de RUM; chat subira sem RUM."
        fi
    else
        info "OpenObserve nao esta ativo agora; chat subira sem RUM."
    fi
fi

export RUM_CLIENT_TOKEN

# ==========================================
# SUBIR COM DOCKER COMPOSE
# ==========================================

info "Iniciando servico ${SERVICE_NAME} via Docker Compose (${COMPOSE_FILE})..."

docker compose -f "$COMPOSE_FILE" up -d --build "$SERVICE_NAME"

# ==========================================
# AGUARDAR INICIALIZACAO
# ==========================================

READY=false

if command -v curl >/dev/null 2>&1; then
    info "Aguardando inicializacao na porta ${HTTP_PORT}..."

    for _ in $(seq 1 30); do
        if curl -fsS "http://127.0.0.1:${HTTP_PORT}/apichat" >/dev/null 2>&1; then
            READY=true
            break
        fi

        if [[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || echo false)" != "true" ]]; then
            error "Container parou durante a inicializacao."
            docker compose -f "$COMPOSE_FILE" logs --tail 80 "$SERVICE_NAME"
            exit 1
        fi

        sleep 2
    done
fi

# ==========================================
# IDENTIFICAR ENDERECO DE ACESSO
# ==========================================

HOST="localhost"
if command -v curl >/dev/null 2>&1; then
    PUBLIC_IP="$(curl -fsS --max-time 5 https://checkip.amazonaws.com 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$PUBLIC_IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        HOST="$PUBLIC_IP"
    fi
fi

# ==========================================
# RESULTADO
# ==========================================

echo
echo "=========================================="
echo "        QUANTUM CHAT - FIAP LAB"
echo "=========================================="

if [[ "$READY" == "true" ]]; then
    ok "Quantum Chat iniciado com sucesso."
elif command -v curl >/dev/null 2>&1; then
    warn "Container iniciado, mas verificacao em /apichat nao confirmou."
    echo "Consulte: docker compose -f ${COMPOSE_FILE} logs ${SERVICE_NAME}"
else
    ok "Container iniciado via Docker Compose."
fi

echo
echo "CHAT (FRONTEND):"
echo -e "${GREEN}  http://${HOST}:${HTTP_PORT}/${NC}"

echo
echo "API REST:"
echo -e "${GREEN}  http://${HOST}:${HTTP_PORT}/apichat${NC}"

echo
echo "SWAGGER UI:"
echo -e "${GREEN}  http://${HOST}:${HTTP_PORT}/q/swagger-ui${NC}"

echo
echo "WEBSOCKET:"
echo -e "${GREEN}  ws://${HOST}:${HTTP_PORT}/chat/{username}${NC}"

echo
echo "COMANDOS:"
echo "  docker compose -f ${COMPOSE_FILE} logs -f ${SERVICE_NAME}"
echo "  docker compose -f ${COMPOSE_FILE} stop ${SERVICE_NAME}"
echo "  docker compose -f ${COMPOSE_FILE} down"
echo "=========================================="
