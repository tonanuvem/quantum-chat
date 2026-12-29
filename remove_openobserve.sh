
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

if [[ "$PURGE" == "true" ]]; then

    if [[ -d "$DATA_DIR" ]]; then

        info "Removendo dados persistentes..."

        rm -rf -- "$DATA_DIR"

        ok "Dados removidos."

    else

        warn "Diretorio de dados nao encontrado."

    fi

    # ======================================
    # REMOVER IMAGEM
    # ======================================

    if docker image inspect "$IMAGE" >/dev/null 2>&1; then

        info "Removendo imagem Docker..."

        docker image rm "$IMAGE"

        ok "Imagem removida."

    else

        warn "Imagem Docker nao encontrada."

    fi

    ok "Remocao definitiva concluida."

else

    # ======================================
    # PRESERVAR DADOS
    # ======================================

    echo
    info "Dados persistentes preservados."

    echo "Diretorio: ${DATA_DIR}"

    echo
    info "Para remover tambem os dados e a imagem:"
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
    ok "OpenObserve removido completamente."
else
    ok "Container removido. Dados preservados."
fi

echo "=========================================="
