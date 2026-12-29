
#!/usr/bin/env bash
#
# OpenObserve OSS - Self Hosted
# Laboratorio Ubuntu / FIAP
#

set -Eeuo pipefail

# ==========================================
# CONFIGURACOES
# ==========================================

CONTAINER_NAME="openobserve"
IMAGE="public.ecr.aws/zinclabs/openobserve:latest"

HTTP_PORT="5080"
GRPC_PORT="5081"

ROOT_EMAIL="quantum@fiap.com.br"
ROOT_PASSWORD="fiap"

DATA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/data"

# ==========================================
# FUNCOES
# ==========================================

info()  { echo -e "\033[1;34m[INFO]\033[0m $*"; }
ok()    { echo -e "\033[1;32m[ OK ]\033[0m $*"; }
warn()  { echo -e "\033[1;33m[WARN]\033[0m $*"; }
error() { echo -e "\033[1;31m[ERRO]\033[0m $*" >&2; }

# Cores
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

# ==========================================
# VERIFICAR DEPENDENCIAS
# ==========================================

if ! command -v docker >/dev/null 2>&1; then
    error "Docker nao instalado."
    echo "Instale com: curl -fsSL https://get.docker.com | sudo sh"
    exit 1
fi

if ! command -v curl >/dev/null 2>&1; then
    error "curl nao instalado."
    exit 1
fi

if ! docker info >/dev/null 2>&1; then
    error "Docker nao esta ativo ou sem permissao."
    echo "Execute: sudo systemctl start docker"
    exit 1
fi

# ==========================================
# OBTER IP PUBLICO
# ==========================================

info "Identificando IP publico..."

PUBLIC_IP="$(curl -fsS --max-time 10 https://checkip.amazonaws.com | tr -d '[:space:]')" || {
    error "Nao foi possivel identificar o IP publico."
    exit 1
}

if [[ ! "$PUBLIC_IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    error "IP publico invalido: ${PUBLIC_IP}"
    exit 1
fi

ok "IP publico: ${PUBLIC_IP}"

# ==========================================
# VERIFICAR CONTAINER EXISTENTE
# ==========================================

if docker container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then

    if [[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME")" == "true" ]]; then
        ok "OpenObserve ja esta em execucao."

        docker ps --filter "name=^/${CONTAINER_NAME}$"

        echo
        echo "Interface Web:"
        echo "  http://${PUBLIC_IP}:${HTTP_PORT}"

        echo
        echo "OTLP HTTP:"
        echo "  http://${PUBLIC_IP}:${HTTP_PORT}/api/default"

        echo
        echo "OTLP gRPC:"
        echo "  ${PUBLIC_IP}:${GRPC_PORT}"

        exit 0
    fi

    info "Removendo container anterior parado..."
    docker rm "$CONTAINER_NAME" >/dev/null
fi

# ==========================================
# PREPARAR DIRETORIO
# ==========================================

info "Preparando diretorio de dados..."

mkdir -p "$DATA_DIR"

# ==========================================
# BAIXAR IMAGEM
# ==========================================

info "Baixando imagem OpenObserve OSS..."

docker pull "$IMAGE"

# ==========================================
# INICIAR OPENOBSERVE
# ==========================================

info "Iniciando OpenObserve..."

docker run -d \
    --name "$CONTAINER_NAME" \
    --hostname openobserve \
    --restart unless-stopped \
    -p "${HTTP_PORT}:5080" \
    -p "${GRPC_PORT}:5081" \
    -v "${DATA_DIR}:/data" \
    -e ZO_DATA_DIR="/data" \
    -e ZO_ROOT_USER_EMAIL="$ROOT_EMAIL" \
    -e ZO_ROOT_USER_PASSWORD="$ROOT_PASSWORD" \
    "$IMAGE"

# ==========================================
# AGUARDAR INICIALIZACAO
# ==========================================

info "Aguardando inicializacao..."

READY=false

for i in $(seq 1 30); do

    if curl -fsS "http://127.0.0.1:${HTTP_PORT}/healthz" >/dev/null 2>&1; then
        READY=true
        break
    fi

    if [[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME")" != "true" ]]; then
        error "Container parou durante a inicializacao."
        docker logs --tail 80 "$CONTAINER_NAME"
        exit 1
    fi

    sleep 2
done

# ==========================================
# RESULTADO
# ==========================================

echo
echo "=========================================="
echo "       OPENOBSERVE OSS - FIAP LAB"
echo "=========================================="

if [[ "$READY" == "true" ]]; then
    ok "OpenObserve iniciado com sucesso."
else
    warn "Container iniciado, mas health check nao confirmou."
    echo "Consulte: docker logs ${CONTAINER_NAME}"
fi

#echo
#echo "IP PUBLICO:"
#echo "  ${PUBLIC_IP}"

echo
echo "INTERFACE WEB:"
echo -e "${GREEN}          http://${PUBLIC_IP}:${HTTP_PORT} ${NC}"

echo
echo "ADMINISTRADOR:"
echo -e "${GREEN}          ${ROOT_EMAIL} ${NC}"

echo
echo "SENHA:"
echo -e "${GREEN}          ${ROOT_PASSWORD} ${NC}"

#echo
#echo "OTLP HTTP:"
#echo "  http://${PUBLIC_IP}:${HTTP_PORT}/api/default"

#echo
#echo "OTLP gRPC:"
#echo "  ${PUBLIC_IP}:${GRPC_PORT}"

#echo
#echo "DADOS PERSISTENTES:"
#echo "  ${DATA_DIR}"

echo
echo "COMANDOS:"
echo "  docker logs -f ${CONTAINER_NAME}"
#echo "  docker stats ${CONTAINER_NAME}"
#echo "  docker restart ${CONTAINER_NAME}"
#echo "  docker stop ${CONTAINER_NAME}"
#echo "  ./remove_openobserve.sh"
#echo "  ./remove_openobserve.sh --purge"

echo "=========================================="
