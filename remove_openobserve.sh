#!/usr/bin/env bash
#
# remove_openobserve.sh
# OpenObserve OSS - FIAP Observability Lab
#
# Uso:
#   ./remove_openobserve.sh
#   ./remove_openobserve.sh --purge
#

set -Eeuo pipefail

# ==========================================
# CONFIGURACOES
# ==========================================

CONTAINER_NAME="openobserve"

IMAGE="public.ecr.aws/zinclabs/openobserve:latest"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

DATA_DIR="${SCRIPT_DIR}/data"

# ==========================================
# FUNCOES
# ==========================================

info() {
    echo -e "\033[1;34m[INFO]\033[0m $*"
}

ok() {
    echo -e "\033[1;32m[ OK ]\033[0m $*"
}

warn() {
    echo -e "\033[1;33m[WARN]\033[0m $*"
}

error() {
    echo -e "\033[1;31m[ERRO]\033[0m $*" >&2
}

# ==========================================
# PARAMETROS
# ==========================================

PURGE=false

if [[ "${1:-}" == "--purge" ]]; then
    PURGE=true

elif [[ $# -gt 0 ]]; then
    error "Parametro invalido: $1"
    echo
    echo "Uso:"
    echo "  $0"
    echo "  $0 --purge"
    exit 1
fi

# ==========================================
# VERIFICAR DOCKER
# ==========================================

if ! command -v docker >/dev/null 2>&1; then
    error "Docker nao esta instalado."
    exit 1
fi

if ! docker info >/dev/null 2>&1; then
    error "Docker nao esta ativo ou sem permissao."
    exit 1
fi

# ==========================================
# IDENTIFICACAO
# ==========================================

echo
echo "=========================================="
echo "       REMOCAO DO OPENOBSERVE OSS"
echo "=========================================="

# ==========================================
# CONFIRMAR PURGE
# ==========================================

if [[ "$PURGE" == "true" ]]; then

    echo
    warn "ATENCAO: REMOCAO DEFINITIVA"
    echo
    echo "Serão removidos:"
    echo "  - Container: ${CONTAINER_NAME}"
    echo "  - Dados:     ${DATA_DIR}"
    echo "  - Imagem:    ${IMAGE}"
    echo
    echo "Esta operacao nao pode ser desfeita."
    echo

    read -r -p "Digite DELETE para confirmar: " CONFIRM

    if [[ "$CONFIRM" != "DELETE" ]]; then
        warn "Operacao cancelada."
        exit 0
    fi
fi

# ==========================================
# PARAR E REMOVER CONTAINER
# ==========================================

if docker container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then

    info "Parando container..."

    if [[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME")" == "true" ]]; then
        docker stop "$CONTAINER_NAME" >/dev/null
    fi

    info "Removendo container..."

    docker rm "$CONTAINER_NAME" >/dev/null

    ok "Container removido."

else

    warn "Container ${CONTAINER_NAME} nao encontrado."

fi

# ==========================================
# REMOVER DADOS
# ==========================================

if [[ -d "$DATA_DIR" || -L "$DATA_DIR" ]]; then

    info "Removendo dados persistentes (${DATA_DIR})..."

    if ! rm -rf -- "$DATA_DIR" 2>/dev/null; then
        if [[ "$EUID" -ne 0 ]] && command -v sudo >/dev/null 2>&1; then
            warn "Permissao insuficiente para remover ${DATA_DIR}. Tentando com sudo..."
            sudo rm -rf -- "$DATA_DIR"
        else
            rm -rf -- "$DATA_DIR"
        fi
    fi

    ok "Dados e diretorio removidos: ${DATA_DIR}"

else

    warn "Diretorio de dados nao encontrado: ${DATA_DIR}"

fi

# ==========================================
# REMOVER IMAGEM (APENAS COM --purge)
# ==========================================

if [[ "$PURGE" == "true" ]]; then

    if docker image inspect "$IMAGE" >/dev/null 2>&1; then

        info "Removendo imagem Docker..."

        docker image rm "$IMAGE"

        ok "Imagem removida."

    else

        warn "Imagem Docker nao encontrada."

    fi

    ok "Remocao definitiva concluida."

else

    echo
    info "Imagem Docker preservada: ${IMAGE}"

    echo
    info "Para remover tambem a imagem Docker:"
    echo "  $0 --purge"

fi

# ==========================================
# RESULTADO
# ==========================================

echo
echo "=========================================="
echo "       PROCESSO FINALIZADO"
echo "=========================================="

if [[ "$PURGE" == "true" ]]; then
    ok "OpenObserve removido completamente (container, dados e imagem)."
else
    ok "Container e dados removidos. Imagem preservada."
fi

echo "=========================================="
