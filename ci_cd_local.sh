#!/usr/bin/env bash
#
# ci_cd_local.sh
# Pipeline simplificado de CI/CD LOCAL para as 3 versoes didaticas do laboratorio:
#   - v1 -> branch main              (Base O2 + OTel + Chat + Synthetics + Pipelines)
#   - v2 -> branch ollama            (+ Ollama 3 modelos + Warmup + Profiling + Dashboard)
#   - v3 -> branch ollama-governanca (+ Modal LGPD/Guardrails + Feedback + Testes + Alertas Teams)
#
# Uso:
#   ./ci_cd_local.sh v1          # Valida (CI) e faz deploy local (CD) da versao v1
#   ./ci_cd_local.sh v2          # Valida (CI) e faz deploy local (CD) da versao v2
#   ./ci_cd_local.sh v3          # Valida (CI) e faz deploy local (CD) da versao v3
#   ./ci_cd_local.sh --status    # Mostra versao/branch ativa e containers rodando
#   ./ci_cd_local.sh --ci-only   # Roda apenas a etapa de CI na branch atual
#

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHAT_DIR="${SCRIPT_DIR}/chat"
COMPOSE_FILE="${SCRIPT_DIR}/docker-compose.yml"

info()  { echo -e "\033[1;34m[INFO]\033[0m $*"; }
ok()    { echo -e "\033[1;32m[ OK ]\033[0m $*"; }
warn()  { echo -e "\033[1;33m[WARN]\033[0m $*"; }
error() { echo -e "\033[1;31m[ERRO]\033[0m $*" >&2; }

version_to_branch() {
    case "$1" in
        v1) echo "main" ;;
        v2) echo "ollama" ;;
        v3) echo "ollama-governanca" ;;
        *)  return 1 ;;
    esac
}

branch_to_version() {
    case "$1" in
        main)              echo "v1" ;;
        ollama)            echo "v2" ;;
        ollama-governanca) echo "v3" ;;
        *)                 echo "custom" ;;
    esac
}

run_ci() {
    local label="$1"
    echo
    info "=== [CI] Validando ${label} ==="

    # 1. Sintaxe dos scripts shell
    local sh_files=( "${SCRIPT_DIR}"/*.sh )
    bash -n "${sh_files[@]}"
    ok "bash -n OK (${#sh_files[@]} scripts)."

    # 2. Validacao do docker-compose.yml
    docker compose -f "$COMPOSE_FILE" config -q
    ok "docker-compose.yml valido."

    # 3. Higiene Git (garante que data/, ollama-data/ e .env nao estao rastreados)
    if git -C "$SCRIPT_DIR" ls-files | grep -qE '^(data/|ollama-data/|\.env$|.*\.pb$|.*\.jfr$)'; then
        error "Artefato sensivel/runtime rastreado no Git! Corrija antes do deploy."
        exit 1
    fi
    ok "Higiene Git OK (sem data/, ollama-data/ ou .env rastreados)."

    # 4. Scan basico de tokens/segredos em arquivos rastreados
    if git -C "$SCRIPT_DIR" grep -nE 'ghp_[A-Za-z0-9]{20,}|gho_[A-Za-z0-9]{20,}|o2oi_[A-Za-z0-9]{12,}|o2syn_[A-Za-z0-9]{12,}' >/dev/null 2>&1; then
        error "Possivel token/segredo encontrado em arquivos rastreados!"
        exit 1
    fi
    ok "Secret scan basico OK."

    # 5. Build e testes unitarios Quarkus (JUnit)
    info "Executando ./mvnw test package -DskipITs..."
    (cd "$CHAT_DIR" && ./mvnw -q test package -DskipITs)
    ok "Testes unitarios e build Quarkus OK."
}

run_cd() {
    local version="$1"
    local branch="$2"
    echo
    info "=== [CD] Publicando ${version} (branch ${branch}) ==="

    # Garante OpenObserve e OTel Collector rodando sem apagar ./data/
    mkdir -p "${SCRIPT_DIR}/data"
    docker compose -f "$COMPOSE_FILE" up -d openobserve otel-collector

    local i
    for i in $(seq 1 30); do
        if curl -fsS --max-time 2 "http://127.0.0.1:5080/healthz" >/dev/null 2>&1; then
            break
        fi
        sleep 1
    done
    ok "OpenObserve pronto (dados historicos preservados em ./data/)."

    # Se a versao tem servico ollama (v2/v3), sobe sem re-baixar modelos ja presentes
    if [[ "$version" == "v2" || "$version" == "v3" ]]; then
        mkdir -p "${SCRIPT_DIR}/ollama-data"
        docker compose -f "$COMPOSE_FILE" up -d ollama
        ok "Container ollama ativo."
    fi

    # Rebuild e subida do chat preservando token de RUM
    "${SCRIPT_DIR}/chat_run.sh"

    # Tag local de imagem para facilitar rollback/comparacao didatica
    if docker image inspect quantum-chat:latest >/dev/null 2>&1; then
        docker tag quantum-chat:latest "quantum-chat:${version}"
        ok "Imagem tageada localmente: quantum-chat:${version}"
    fi

    # Aplica configuracoes declarativas que existem naquela versao
    [[ -x "${SCRIPT_DIR}/pipeline_run.sh"  ]] && "${SCRIPT_DIR}/pipeline_run.sh"  >/dev/null && ok "pipeline_run.sh aplicado."
    [[ -x "${SCRIPT_DIR}/dashboard_run.sh" ]] && "${SCRIPT_DIR}/dashboard_run.sh" >/dev/null && ok "dashboard_run.sh aplicado."
    [[ -x "${SCRIPT_DIR}/alerts_run.sh"    ]] && "${SCRIPT_DIR}/alerts_run.sh"    >/dev/null && ok "alerts_run.sh aplicado."

    # Smoke test pos-deploy
    info "Executando smoke test..."
    curl -fsS --max-time 5 "http://127.0.0.1:8080/" >/dev/null
    ok "GET / -> HTTP 200"
    if [[ "$version" == "v2" || "$version" == "v3" ]]; then
        curl -fsS --max-time 5 "http://127.0.0.1:8080/ollama/models" >/dev/null
        ok "GET /ollama/models -> HTTP 200"
    fi
    if [[ "$version" == "v3" ]]; then
        local cfg_json
        cfg_json="$(curl -fsS --max-time 5 "http://127.0.0.1:8080/ollama/config")"
        ok "GET /ollama/config -> ${cfg_json}"
    fi

    echo
    echo "=========================================="
    echo "     CI/CD LOCAL CONCLUIDO (${version})"
    echo "=========================================="
    ok "Branch ativa:   ${branch}"
    ok "Imagem local:   quantum-chat:${version}"
    ok "Frontend Chat:  http://127.0.0.1:8080/"
    ok "OpenObserve:    http://127.0.0.1:5080/"
    echo "=========================================="
}

show_status() {
    local branch ver
    branch="$(git -C "$SCRIPT_DIR" branch --show-current)"
    ver="$(branch_to_version "$branch")"
    echo "=========================================="
    echo "       CI/CD LOCAL - STATUS ATUAL"
    echo "=========================================="
    echo "Branch ativa: ${branch} (versao: ${ver})"
    echo
    echo "Mapeamento:"
    echo "  v1 -> main"
    echo "  v2 -> ollama"
    echo "  v3 -> ollama-governanca"
    echo
    echo "Containers:"
    docker ps --format '  - {{.Names}}\t{{.Status}}'
    echo
    echo "Tags locais quantum-chat:"
    docker images quantum-chat --format '  - {{.Repository}}:{{.Tag}} ({{.Size}})' || true
    echo "=========================================="
}

MODE="${1:-}"
if [[ -z "$MODE" || "$MODE" == "-h" || "$MODE" == "--help" ]]; then
    sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
fi

case "$MODE" in
    --status)
        show_status
        ;;
    --ci-only)
        CUR_BRANCH="$(git -C "$SCRIPT_DIR" branch --show-current)"
        run_ci "$(branch_to_version "$CUR_BRANCH") (${CUR_BRANCH})"
        ;;
    v1|v2|v3)
        TARGET_BRANCH="$(version_to_branch "$MODE")"
        if [[ -n "$(git -C "$SCRIPT_DIR" status --porcelain)" ]]; then
            error "Ha alteracoes nao commitadas. Faca commit/stash antes de trocar de versao."
            exit 1
        fi
        CUR_BRANCH="$(git -C "$SCRIPT_DIR" branch --show-current)"
        if [[ "$CUR_BRANCH" != "$TARGET_BRANCH" ]]; then
            info "Alternando branch: ${CUR_BRANCH} -> ${TARGET_BRANCH} (${MODE})"
            git -C "$SCRIPT_DIR" checkout "$TARGET_BRANCH"
        fi
        run_ci "${MODE} (${TARGET_BRANCH})"
        run_cd "$MODE" "$TARGET_BRANCH"
        ;;
    *)
        error "Opcao desconhecida: ${MODE}. Use: v1 | v2 | v3 | --ci-only | --status"
        exit 1
        ;;
esac
