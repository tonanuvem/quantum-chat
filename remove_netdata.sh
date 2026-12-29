
#!/bin/bash

# ==================================================
# NETDATA - REMOCAO VIA DOCKER
# ==================================================

CONTAINER="netdata"

echo
echo "=================================================="
echo "          NETDATA - REMOCAO"
echo "=================================================="
echo

# Verificar Docker
if ! command -v docker >/dev/null 2>&1; then
    echo "ERRO: Docker nao esta instalado."
    exit 1
fi

if ! docker info >/dev/null 2>&1; then
    echo "ERRO: Docker indisponivel ou sem permissao."
    exit 1
fi

# Verificar parametros
REMOVE_VOLUMES=false

if [ "$1" = "--volumes" ]; then
    REMOVE_VOLUMES=true
elif [ -n "$1" ]; then
    echo "Uso: $0 [--volumes]"
    exit 1
fi

# Parar e remover container
echo "[1/3] Verificando container..."

if docker container inspect "$CONTAINER" >/dev/null 2>&1; then

    echo "[2/3] Parando container..."

    if [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER")" = "true" ]; then
        docker stop "$CONTAINER"
    fi

    echo "Removendo container..."
    docker rm "$CONTAINER"

else
    echo "Container Netdata nao encontrado."
fi

# Remover volumes, se solicitado
echo "[3/3] Verificando volumes..."

if [ "$REMOVE_VOLUMES" = true ]; then

    echo "Removendo volumes do Netdata..."

    for VOLUME in netdataconfig netdatalib netdatacache; do
        if docker volume inspect "$VOLUME" >/dev/null 2>&1; then
            docker volume rm "$VOLUME"
        fi
    done

    echo "Volumes removidos."

else

    echo "Volumes preservados:"
    echo "  - netdataconfig"
    echo "  - netdatalib"
    echo "  - netdatacache"

fi

echo
echo "=================================================="
echo "          REMOCAO CONCLUIDA"
echo "=================================================="
echo
