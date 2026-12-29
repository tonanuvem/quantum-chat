
#!/bin/bash

# ==================================================
# Monitoramento de recursos do Ubuntu
# CPU, Memória, Disco e Diretórios
# ==================================================

# Cores
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m'

clear

echo -e "${GREEN}=================================================="
echo "          MONITORAMENTO DE RECURSOS"
echo -e "==================================================${NC}"
echo "Hostname : $(hostname)"
echo "Data     : $(date '+%d/%m/%Y %H:%M:%S')"
echo "Sistema  : $(lsb_release -ds 2>/dev/null || grep PRETTY_NAME /etc/os-release | cut -d= -f2 | tr -d '"')"
echo


# --------------------------------------------------
echo -e "${BLUE}[1] UTILIZACAO DE CPU${NC}"
echo "Comando: top -bn1 | awk"
echo "Apresenta o percentual de CPU utilizado, distribuido por categoria."
echo

LC_ALL=C top -bn1 | awk -F'[, ]+' '
/^%Cpu/ {
    uso = 100 - $8
    printf "  Utilizacao total : %5.1f%%\n", uso
    printf "  Usuario          : %5.1f%%\n", $2
    printf "  Sistema           : %5.1f%%\n", $4
    printf "  Ocioso            : %5.1f%%\n", $8
    printf "  I/O Wait          : %5.1f%%\n", $10
}
/load average:/ {
    sub(/^.*load average: */, "")
    printf "\n  Carga do sistema  : %s\n", $0
}
'
echo

# --------------------------------------------------
echo -e "${BLUE}[2] UTILIZACAO DE MEMORIA${NC}"
echo "Comando: free -h"
echo "Exibe a memoria RAM total, utilizada, disponivel e swap."
echo

free -h
echo

# --------------------------------------------------
echo -e "${BLUE}[3] ESPACO EM DISCO${NC}"
echo "Comando: df -h -x tmpfs -x devtmpfs"
echo "Exibe o espaco utilizado e disponivel nos sistemas de arquivos."
echo

df -h -x tmpfs -x devtmpfs
echo

# --------------------------------------------------
echo -e "${BLUE}[4] DIRETORIOS QUE MAIS OCUPAM ESPACO NA RAIZ /${NC}"
echo "Comando: sudo du -xhd1 / 2>/dev/null | sort -hr"
echo "Identifica os diretorios que mais consomem espaco no disco raiz."
echo

if sudo -n true 2>/dev/null; then
    sudo du -xhd1 / 2>/dev/null | sort -hr
else
    echo -e "${YELLOW}Necessario executar com sudo para visualizar todos os diretorios.${NC}"
    sudo du -xhd1 / 2>/dev/null | sort -hr
fi

echo
echo -e "${GREEN}=================================================="
echo "           VERIFICACAO CONCLUIDA"
echo -e "==================================================${NC}"
