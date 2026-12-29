#!/usr/bin/env bash
#
# ollama_run.sh
# Prepara e sobe o laboratorio completo de LLM Observability com 1 comando
# (ideal apos: git checkout ollama && ./ollama_run.sh):
#   1. Garante OpenObserve e OTel Collector ativos (se parados)
#   2. Sobe o container Ollama na mesma rede Docker Compose
#   3. Baixa 3 modelos de familias e tamanhos distintos
#   4. Recompila o Quarkus Chat e reinicia o container com seletor + warmup
#
# Uso:
#   ./ollama_run.sh                 # Fluxo completo (stack + ollama + pull + chat)
#   ./ollama_run.sh --no-pull       # Sobe stack/ollama e rebuilda chat sem baixar modelos
#   ./ollama_run.sh --no-chat       # Apenas sobe ollama e baixa modelos
#   ./ollama_run.sh --status        # Lista status, modelos e espaco em disco
#   ./ollama_run.sh --test [MODEL]  # Faz 1 prompt curto de teste (padrao: gemma2:2b)
#

set -Eeuo pipefail

# ==========================================
# CONFIGURACOES
# ==========================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="${SCRIPT_DIR}/docker-compose.yml"
CHAT_DIR="${SCRIPT_DIR}/chat"
OLLAMA_CONTAINER="ollama"
OLLAMA_URL="http://127.0.0.1:11434"
OLLAMA_DATA_DIR="${SCRIPT_DIR}/ollama-data"
OPENOBSERVE_URL="http://127.0.0.1:5080"

# 3 familias e tamanhos distintos (compativeis com CPU + 15 GiB RAM; ~8.8 GB total):
#   - Tier 1 (~2.6B - Google):    rapido / baseline leve
#   - Tier 2 (~3.8B - Microsoft): equilibrado / instrucoes precisas
#   - Tier 3 (~7B   - DeepSeek):  reasoning (<think>), evidencia salto de TTFT, tokens e RAM
MODELS=(
    "gemma2:2b"
    "phi4-mini"
    "deepseek-r1:7b"
)

# ==========================================
# FUNCOES
# ==========================================

info()  { echo -e "\033[1;34m[INFO]\033[0m $*"; }
ok()    { echo -e "\033[1;32m[ OK ]\033[0m $*"; }
warn()  { echo -e "\033[1;33m[WARN]\033[0m $*"; }
error() { echo -e "\033[1;31m[ERRO]\033[0m $*" >&2; }

check_deps() {
    local cmd
    for cmd in docker curl python3; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            error "Dependencia ausente: ${cmd}"
            exit 1
        fi
    done

    if ! docker compose version >/dev/null 2>&1; then
        error "Plugin 'docker compose' nao encontrado."
        exit 1
    fi
}

ensure_observability_stack() {
    if curl -fsS --max-time 2 "${OPENOBSERVE_URL}/healthz" >/dev/null 2>&1; then
        info "OpenObserve ja esta ativo em ${OPENOBSERVE_URL}."
        # Garante que o otel-collector tambem esteja rodando
        docker compose -f "$COMPOSE_FILE" up -d otel-collector >/dev/null 2>&1 || true
        return 0
    fi

    info "Subindo OpenObserve e OTel Collector..."
    mkdir -p "${SCRIPT_DIR}/data"
    docker compose -f "$COMPOSE_FILE" up -d openobserve otel-collector

    local i
    for i in $(seq 1 30); do
        if curl -fsS --max-time 2 "${OPENOBSERVE_URL}/healthz" >/dev/null 2>&1; then
            ok "OpenObserve pronto em ${OPENOBSERVE_URL}."
            return 0
        fi
        sleep 1
    done
    warn "OpenObserve nao respondeu em 30s; seguindo mesmo assim."
}

wait_for_ollama() {
    info "Aguardando Ollama responder em ${OLLAMA_URL}/api/tags..."
    local i
    for i in $(seq 1 30); do
        if curl -fsS --max-time 2 "${OLLAMA_URL}/api/tags" >/dev/null 2>&1; then
            ok "Ollama pronto em ${OLLAMA_URL}."
            return 0
        fi
        sleep 1
    done
    error "Ollama nao respondeu apos 30s. Verifique: docker logs ${OLLAMA_CONTAINER}"
    return 1
}

start_ollama() {
    mkdir -p "$OLLAMA_DATA_DIR"
    info "Subindo servico '${OLLAMA_CONTAINER}' via docker compose..."
    docker compose -f "$COMPOSE_FILE" up -d "$OLLAMA_CONTAINER"
    wait_for_ollama
}

pull_models() {
    echo
    info "Baixando modelos para comparativo (${#MODELS[@]} familias/tiers; total ~8.8 GB)..."
    local model
    for model in "${MODELS[@]}"; do
        info "Pull: ${model}..."
        docker exec "$OLLAMA_CONTAINER" ollama pull "$model"
        ok "Modelo pronto: ${model}"
    done
}

rebuild_chat() {
    echo
    info "Recompilando Quantum Chat (Quarkus) com integracao Ollama + warmup..."
    if [[ ! -x "${CHAT_DIR}/mvnw" ]]; then
        error "Maven Wrapper nao encontrado: ${CHAT_DIR}/mvnw"
        exit 1
    fi
    (cd "$CHAT_DIR" && ./mvnw -q package -DskipTests)
    ok "Quarkus empacotado com sucesso."

    if [[ -x "${SCRIPT_DIR}/chat_run.sh" ]]; then
        "${SCRIPT_DIR}/chat_run.sh"
    else
        docker compose -f "$COMPOSE_FILE" up -d --build chat
    fi
}

show_status() {
    echo "=========================================="
    echo "       OLLAMA STATUS - QUANTUM LAB"
    echo "=========================================="
    if ! curl -fsS --max-time 3 "${OLLAMA_URL}/api/tags" >/dev/null 2>&1; then
        warn "Ollama nao esta respondendo em ${OLLAMA_URL}."
        echo "Execute: ./ollama_run.sh"
        echo "=========================================="
        return 1
    fi

    curl -fsS "${OLLAMA_URL}/api/tags" | python3 -c "
import sys, json
models = json.load(sys.stdin).get('models', [])
print(f'Modelos instalados ({len(models)}):')
for m in models:
    name = m.get('name', '?')
    psize = m.get('details', {}).get('parameter_size', '?')
    quant = m.get('details', {}).get('quantization_level', '?')
    gb = m.get('size', 0) / (1024 ** 3)
    print(f'  - {name:16} | params={psize:6} | quant={quant:6} | disco={gb:.2f} GB')
"
    echo
    if [[ -d "$OLLAMA_DATA_DIR" ]]; then
        info "Espaco em ${OLLAMA_DATA_DIR}: $(du -sh "$OLLAMA_DATA_DIR" | awk '{print $1}')"
    fi
    echo "=========================================="
}

test_model() {
    local model="${1:-gemma2:2b}"
    info "Testando '${model}' via ${OLLAMA_URL}/api/generate..."
    curl -fsS --max-time 180 \
        -H "Content-Type: application/json" \
        -X POST "${OLLAMA_URL}/api/generate" \
        -d "{\"model\":\"${model}\",\"prompt\":\"Explique em uma frase o que e Observabilidade.\",\"stream\":false}" \
        | python3 -c "
import sys, json
d = json.load(sys.stdin)
eval_s = d.get('eval_duration', 0) / 1e9
tok_out = d.get('eval_count', 0)
tps = (tok_out / eval_s) if eval_s > 0 else 0
print('Resposta:', d.get('response', '').strip())
print(f'Metricas: in={d.get(\"prompt_eval_count\",0)} out={tok_out} load_ms={d.get(\"load_duration\",0)/1e6:.0f} total_ms={d.get(\"total_duration\",0)/1e6:.0f} vel={tps:.1f} tok/s')
"
}

print_summary() {
    echo
    echo "=========================================="
    echo "         OLLAMA - QUANTUM LAB"
    echo "=========================================="
    ok "Endpoint host:    ${OLLAMA_URL}"
    ok "Endpoint Docker:  http://${OLLAMA_CONTAINER}:11434"
    ok "Modelos tier:     ${MODELS[*]}"
    ok "Limite em RAM:    OLLAMA_MAX_LOADED_MODELS=1 (evita OOM)"
    ok "Aquecimento:      POST /ollama/warmup (automatico ao trocar modelo no chat)"
    echo
    echo "COMANDOS:"
    echo "  ./ollama_run.sh --status            # Ver modelos instalados"
    echo "  ./ollama_run.sh --test gemma2:2b    # Testar 1 modelo rapidamente"
    echo "  ./ollama_run.sh --no-pull           # Subir stack/chat sem baixar modelos"
    echo "=========================================="
}

# ==========================================
# MAIN
# ==========================================

MODE="${1:-all}"
ARG2="${2:-}"

check_deps

case "$MODE" in
    all)
        ensure_observability_stack
        start_ollama
        pull_models
        rebuild_chat
        show_status
        print_summary
        ;;
    --no-pull)
        ensure_observability_stack
        start_ollama
        rebuild_chat
        print_summary
        ;;
    --no-chat)
        start_ollama
        pull_models
        show_status
        print_summary
        ;;
    --status)
        show_status
        ;;
    --test)
        test_model "$ARG2"
        ;;
    -h|--help)
        sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
        ;;
    *)
        error "Opcao desconhecida: ${MODE}"
        echo "Use: ./ollama_run.sh [--no-pull | --no-chat | --status | --test [MODEL] | --help]"
        exit 1
        ;;
esac
