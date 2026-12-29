
#!/bin/bash

# ==================================================
# NETDATA - INSTALACAO E EXECUCAO VIA DOCKER
# ==================================================

CONTAINER="netdata"
IMAGE="netdata/netdata"
PORT="19999"

VOLUMES=(
    "netdataconfig:/etc/netdata"
    "netdatalib:/var/lib/netdata"
    "netdatacache:/var/cache/netdata"
)

# Cores
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

echo
echo "=================================================="
echo "          NETDATA - MONITORAMENTO"
echo "=================================================="
echo

# --------------------------------------------------
# 1. Verificar Docker
# --------------------------------------------------

echo "[1/5] Verificando Docker..."

if ! command -v docker >/dev/null 2>&1; then
    echo "ERRO: Docker nao esta instalado."
    exit 1
fi

if ! docker info >/dev/null 2>&1; then
    echo "ERRO: Docker nao esta em execucao ou sem permissao."
    echo "Execute novamente utilizando sudo."
    exit 1
fi

echo "Docker OK."
echo

# --------------------------------------------------
# 2. Verificar container existente
# --------------------------------------------------

echo "[2/5] Verificando container Netdata..."

if docker container inspect "$CONTAINER" >/dev/null 2>&1; then

    if [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER")" = "true" ]; then
        echo "Netdata ja esta em execucao."
    else
        echo "Iniciando container existente..."
        docker start "$CONTAINER"
    fi

else

    # --------------------------------------------------
    # 3. Baixar imagem
    # --------------------------------------------------

    echo "[3/5] Baixando imagem $IMAGE..."

    if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
        docker pull "$IMAGE" || exit 1
    else
        echo "Imagem ja existe localmente."
    fi

    # --------------------------------------------------
    # 4. Criar container
    # --------------------------------------------------

    echo "[4/5] Criando container Netdata..."

    docker run -d \
        --name="$CONTAINER" \
        --hostname="$(hostname)" \
        --pid=host \
        --network=host \
        -v netdataconfig:/etc/netdata \
        -v netdatalib:/var/lib/netdata \
        -v netdatacache:/var/cache/netdata \
        -v /:/host/root:ro,rslave \
        -v /etc/passwd:/host/etc/passwd:ro \
        -v /etc/group:/host/etc/group:ro \
        -v /etc/localtime:/etc/localtime:ro \
        -v /proc:/host/proc:ro \
        -v /sys:/host/sys:ro \
        -v /etc/os-release:/host/etc/os-release:ro \
        -v /var/log:/host/var/log:ro \
        -v /var/run/docker.sock:/var/run/docker.sock:ro \
        -v /run/dbus:/run/dbus:ro \
        --restart unless-stopped \
        --cap-add SYS_PTRACE \
        --cap-add SYS_ADMIN \
        --security-opt apparmor=unconfined \
        "$IMAGE" || exit 1

fi

# --------------------------------------------------
# 5. Informacoes de acesso
# --------------------------------------------------

echo
echo "[5/5] Verificando acesso ao Netdata..."

IP=$(curl -4 -fsS --max-time 5 https://checkip.amazonaws.com 2>/dev/null | tr -d '[:space:]')

if [ -n "$IP" ]; then
    echo
    echo "=================================================="
    echo "          NETDATA INICIADO COM SUCESSO"
    echo "=================================================="
    echo "Hostname : $(hostname)"
    echo "IP       : $IP"
    echo "Porta    : $PORT"
    echo
    echo "Acessar Netdata:"
    echo
    echo -e "${GREEN}        http://$IP:$PORT"
    echo -e "${NC}"
    echo "=================================================="
else
    echo "Netdata iniciado, mas nao foi possivel obter o IP publico."
    echo "Acesso local: http://localhost:$PORT"
fi

echo
echo "Verificar logs: docker logs -f $CONTAINER"
echo "Verificar status: docker ps --filter name=$CONTAINER"
echo
