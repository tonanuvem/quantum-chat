#!/usr/bin/env bash
#
# sonda_sintetica.sh
# Aciona o fluxo nativo de Synthetics (Checks) do OpenObserve v1.3.0 OSS
# e executa os checks localmente (HTTP/API e TCP), enviando resultados
# para o stream `synthetics_results`.
#
# Uso:
#   ./sonda_sintetica.sh                 # Garante location/checks e executa 1 ciclo
#   ./sonda_sintetica.sh --loop [SECS]   # Repete a cada SECS segundos (padrao: 60)
#   ./sonda_sintetica.sh --status        # Lista checks e runs atuais no OpenObserve
#   ./sonda_sintetica.sh --clean         # Remove os checks e a location criados pela sonda
#

set -Eeuo pipefail

# ==========================================
# CONFIGURACOES
# ==========================================

OPENOBSERVE_URL="http://127.0.0.1:5080"
OPENOBSERVE_ORG="default"
OPENOBSERVE_EMAIL="quantum@fiap.com.br"
OPENOBSERVE_PASSWORD="Fiap@123"

CHAT_LOCAL_URL="http://127.0.0.1:8080"
CHAT_DOCKER_HOST="chat"
O2_DOCKER_HOST="openobserve"

LOCATION_ID="lab-local"
LOCATION_LABEL="Lab Local (Docker)"
LOCATION_REGION="lab-local"
LOCATION_PROVIDER="local"
LOCATION_POOL="net-lab-local"

RESULTS_STREAM="synthetics_results"

# ==========================================
# FUNCOES
# ==========================================

info()  { echo -e "\033[1;34m[INFO]\033[0m $*"; }
ok()    { echo -e "\033[1;32m[ OK ]\033[0m $*"; }
warn()  { echo -e "\033[1;33m[WARN]\033[0m $*"; }
error() { echo -e "\033[1;31m[ERRO]\033[0m $*" >&2; }

o2_api() {
    local method="$1"
    local path="$2"
    shift 2
    curl -fsS --max-time 10 \
        -u "${OPENOBSERVE_EMAIL}:${OPENOBSERVE_PASSWORD}" \
        -H "Content-Type: application/json" \
        -X "$method" \
        "${OPENOBSERVE_URL}${path}" \
        "$@"
}

check_deps() {
    local cmd
    for cmd in curl python3; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            error "Dependencia ausente: ${cmd}"
            exit 1
        fi
    done

    if ! curl -fsS --max-time 3 "${OPENOBSERVE_URL}/healthz" >/dev/null 2>&1; then
        error "OpenObserve nao respondeu em ${OPENOBSERVE_URL}/healthz"
        exit 1
    fi
}

get_syn_token() {
    o2_api GET "/api/${OPENOBSERVE_ORG}/synthetics/agent-tokens" \
        | python3 -c "import sys,json; tokens=json.load(sys.stdin).get('tokens',[]); print(tokens[0]['token'] if tokens else '')"
}

ensure_location() {
    local exists
    exists="$(o2_api GET "/api/${OPENOBSERVE_ORG}/synthetics/locations" \
        | python3 -c "import sys,json; locs=json.load(sys.stdin).get('locations',[]); print('yes' if any(l.get('id')=='${LOCATION_ID}' for l in locs) else 'no')")"

    if [[ "$exists" == "yes" ]]; then
        info "Location '${LOCATION_ID}' ja existe."
        return 0
    fi

    # Em OSS, kind='private' exige Enterprise; kind='public' (root-only) e aceito.
    local payload
    payload="$(printf '{"id":"%s","region":"%s","label":"%s","kind":"public","provider":"%s"}' \
        "$LOCATION_ID" "$LOCATION_REGION" "$LOCATION_LABEL" "$LOCATION_PROVIDER")"

    o2_api POST "/api/${OPENOBSERVE_ORG}/synthetics/locations" -d "$payload" >/dev/null
    ok "Location publica '${LOCATION_ID}' (${LOCATION_POOL}) criada."
}

ensure_check() {
    local name="$1"
    local type="$2"
    local target="$3"
    local config_json="$4"
    local description="$5"

    local existing_id
    existing_id="$(o2_api GET "/api/${OPENOBSERVE_ORG}/synthetics" \
        | python3 -c "import sys,json; checks=json.load(sys.stdin).get('checks',[]); target=sys.argv[1]; print(next((c['id'] for c in checks if c.get('name')==target), ''))" "$name")"

    if [[ -n "$existing_id" ]]; then
        echo "$existing_id"
        return 0
    fi

    local payload
    payload="$(python3 -c "
import json, sys
print(json.dumps({
    'name': sys.argv[1],
    'description': sys.argv[5],
    'type': sys.argv[2],
    'target': sys.argv[3],
    'config': json.loads(sys.argv[4]),
    'frequency': {'type': 'minutes', 'interval': 5},
    'locations': [sys.argv[6]],
    'enabled': True,
    'tags': ['lab', 'sonda_sintetica']
}))
" "$name" "$type" "$target" "$config_json" "$description" "$LOCATION_ID")"

    local created_id
    created_id="$(o2_api POST "/api/${OPENOBSERVE_ORG}/synthetics" -d "$payload" \
        | python3 -c "import sys,json; print(json.load(sys.stdin).get('id',''))")"

    if [[ -z "$created_id" ]]; then
        error "Falha ao criar check '${name}'."
        return 1
    fi

    echo "$created_id"
}

trigger_run() {
    local check_id="$1"
    local http_code
    http_code="$(curl -sS -o /dev/null -w "%{http_code}" --max-time 10 \
        -u "${OPENOBSERVE_EMAIL}:${OPENOBSERVE_PASSWORD}" \
        -X POST "${OPENOBSERVE_URL}/api/${OPENOBSERVE_ORG}/synthetics/${check_id}/run")"

    if [[ "$http_code" == "200" || "$http_code" == "202" ]]; then
        return 0
    fi

    warn "Trigger /run para ${check_id} retornou HTTP ${http_code}"
    return 1
}

get_latest_run_id() {
    local check_id="$1"
    o2_api GET "/api/${OPENOBSERVE_ORG}/synthetics/${check_id}/runs" \
        | python3 -c "import sys,json; runs=json.load(sys.stdin).get('runs',[]); print(runs[0]['id'] if runs else '')"
}

run_http_probe() {
    local url="$1"
    local expected_status="$2"
    python3 -c "
import json, time, urllib.request, urllib.error, sys

url = sys.argv[1]
expected = int(sys.argv[2])
t0 = time.monotonic()
http_code = 0
err = None
try:
    req = urllib.request.Request(url, method='GET', headers={'User-Agent': 'sonda_sintetica/1.0'})
    with urllib.request.urlopen(req, timeout=10) as resp:
        http_code = resp.status
        resp.read(4096)
except urllib.error.HTTPError as e:
    http_code = e.code
    err = str(e)
except Exception as e:
    err = str(e)

elapsed_ms = round((time.monotonic() - t0) * 1000, 2)
ok = (http_code == expected)
if not ok and err is None:
    err = f'expected HTTP {expected}, got {http_code}'

print(json.dumps({
    'status': 'passed' if ok else 'failed',
    'http_status': http_code,
    'response_time_ms': elapsed_ms,
    'error': err
}))
" "$url" "$expected_status"
}

run_tcp_probe() {
    local host="$1"
    local port="$2"
    python3 -c "
import json, socket, time, sys

host = sys.argv[1]
port = int(sys.argv[2])
t0 = time.monotonic()
err = None
ok = False
try:
    with socket.create_connection((host, port), timeout=5):
        ok = True
except Exception as e:
    err = str(e)

elapsed_ms = round((time.monotonic() - t0) * 1000, 2)
print(json.dumps({
    'status': 'passed' if ok else 'failed',
    'http_status': 0,
    'response_time_ms': elapsed_ms,
    'error': err
}))
" "$host" "$port"
}

try_ack_best_effort() {
    local syn_token="$1"
    local check_id="$2"
    local run_id="$3"
    local status="$4"
    local latency_ms="$5"
    local err_json="$6"

    if [[ -z "$syn_token" || -z "$run_id" ]]; then
        return 0
    fi

    # Em OSS v1.3.0 sem AWS Lambda/Enterprise, jobs/lease nao esta montado;
    # o ack responde 200 mas descarta como stale_lease. Tentamos mesmo assim
    # para compatibilidade caso o ambiente tenha suporte a lease/Enterprise.
    curl -sS -o /dev/null --max-time 5 \
        -u "${OPENOBSERVE_EMAIL}:${syn_token}" \
        -H "Content-Type: application/json" \
        -X POST "${OPENOBSERVE_URL}/api/${OPENOBSERVE_ORG}/synthetics/jobs/ack" \
        -d "{\"run_id\":\"${run_id}\",\"synthetics_id\":\"${check_id}\",\"status\":\"${status}\",\"response_time_ms\":${latency_ms},\"error\":${err_json},\"claimed_by\":\"${LOCATION_ID}\"}" \
        >/dev/null 2>&1 || true
}

ingest_result() {
    local check_id="$1"
    local run_id="$2"
    local name="$3"
    local type="$4"
    local target="$5"
    local probe_json="$6"

    local record
    record="$(python3 -c "
import json, sys, time
probe = json.loads(sys.argv[6])
rec = {
    '_timestamp': int(time.time() * 1_000_000),
    'synthetics_id': sys.argv[1],
    'run_id': sys.argv[2],
    'synthetics_name': sys.argv[3],
    'type': sys.argv[4],
    'target': sys.argv[5],
    'location': sys.argv[7],
    'pool': sys.argv[8],
    'status': probe['status'],
    'response_time': probe['response_time_ms'],
    'response_time_ms': probe['response_time_ms'],
    'http_status': probe['http_status'],
    'error': probe['error'] or '',
    'source': 'sonda_sintetica.sh'
}
print(json.dumps([rec]))
" "$check_id" "$run_id" "$name" "$type" "$target" "$probe_json" "$LOCATION_ID" "$LOCATION_POOL")"

    o2_api POST "/api/${OPENOBSERVE_ORG}/${RESULTS_STREAM}/_json" -d "$record" >/dev/null
}

process_check() {
    local syn_token="$1"
    local name="$2"
    local type="$3"
    local target="$4"
    local config_json="$5"
    local description="$6"
    local local_probe_target="$7"
    local expected_status="${8:-200}"

    local check_id
    check_id="$(ensure_check "$name" "$type" "$target" "$config_json" "$description")"

    # Dispara run nativa na tela de Synthetics (Opcao 1)
    trigger_run "$check_id" || true

    # Aguarda brevemente o scheduler registrar a run
    local run_id=""
    for _ in 1 2 3; do
        run_id="$(get_latest_run_id "$check_id" || true)"
        [[ -n "$run_id" ]] && break
        sleep 1
    done

    # Executa o check localmente (tambem gera Traces/Metricas/Logs reais no Quarkus)
    local probe_json
    if [[ "$type" == "http" ]]; then
        probe_json="$(run_http_probe "$local_probe_target" "$expected_status")"
    else
        local host="${local_probe_target%:*}"
        local port="${local_probe_target##*:}"
        probe_json="$(run_tcp_probe "$host" "$port")"
    fi

    # Envia resultado real ao stream synthetics_results
    ingest_result "$check_id" "${run_id:-manual}" "$name" "$type" "$target" "$probe_json"

    # Best-effort ack
    local status latency_ms err_json
    read -r status latency_ms err_json < <(python3 -c "
import json, sys
p = json.loads(sys.argv[1])
print(p['status'], p['response_time_ms'], json.dumps(p['error']))
" "$probe_json")
    try_ack_best_effort "$syn_token" "$check_id" "$run_id" "$status" "$latency_ms" "$err_json"

    if [[ "$status" == "passed" ]]; then
        CYCLE_PASSED=$((CYCLE_PASSED + 1))
        ok "[${type^^}] ${name} -> ${status} (${latency_ms} ms) [id=${check_id}]"
    else
        CYCLE_FAILED=$((CYCLE_FAILED + 1))
        warn "[${type^^}] ${name} -> ${status} (${latency_ms} ms, erro=${err_json}) [id=${check_id}]"
    fi

    CYCLE_TOTAL=$((CYCLE_TOTAL + 1))
    local label
    if [[ "$type" == "tcp" ]]; then
        label="${name/ - TCP / (TCP })"
    else
        label="${type^^} ${name#Quantum Chat - }"
    fi
    CYCLE_RESULTS+="$(python3 -c "import json,sys; print(json.dumps({'label':sys.argv[1],'status':sys.argv[2],'latency_ms':float(sys.argv[3])}, ensure_ascii=False))" "$label" "$status" "$latency_ms")"$'\n'
}

post_cycle_summary() {
    local ts summary resp_json http_code latency_ms err
    ts="$(date '+%H:%M:%S')"

    summary="$(python3 -c "
import json, sys

ts = sys.argv[1]
passed = int(sys.argv[2])
total = int(sys.argv[3])
failed = int(sys.argv[4])
items = [json.loads(line) for line in sys.argv[5].splitlines() if line.strip()]

avg_ms = sum(i['latency_ms'] for i in items) / len(items) if items else 0.0
avg_txt = f'{avg_ms:.2f}'.replace('.', ',')

def fmt_item(i):
    st = 'ok' if i['status'] == 'passed' else 'falhou'
    ms = f\"{i['latency_ms']:.2f}\".replace('.', ',')
    return f\"{i['label']} ({st}, {ms} ms)\"

parts = [fmt_item(i) for i in items]
if len(parts) > 1:
    detalhes = ', '.join(parts[:-1]) + ' e ' + parts[-1]
elif parts:
    detalhes = parts[0]
else:
    detalhes = 'nenhum teste executado'

if failed == 0:
    msg = (
        f'Olá! Acabei de concluir um ciclo de monitoramento sintético do nosso laboratório às {ts}. '
        f'Todos os {passed} de {total} testes passaram, com latência média de {avg_txt} ms — '
        f'ou seja, API, frontend, configuração de RUM e portas TCP estão saudáveis. '
        f'Na prática de Observabilidade, esse tipo de sonda proativa verifica a experiência do sistema antes que um usuário sinta impacto; '
        f'em AIOps, cada resultado alimenta séries temporais no OpenObserve para formar uma linha de base, detectar anomalias cedo '
        f'e apoiar diagnósticos automáticos junto com logs, métricas e traces. '
        f'Resumo do ciclo: {detalhes}.'
    )
else:
    msg = (
        f'Atenção! Concluí um ciclo de monitoramento sintético do nosso laboratório às {ts} e encontrei um sinal de degradação: '
        f'apenas {passed} de {total} testes passaram ({failed} falha(s)), com latência média de {avg_txt} ms. '
        f'Em Observabilidade, sondas sintéticas ajudam a detectar indisponibilidade antes que o usuário reclame; '
        f'em AIOps, correlacionar essa falha com logs, métricas e traces no OpenObserve acelera alertas inteligentes e a análise de causa raiz. '
        f'Resumo do ciclo: {detalhes}.'
    )
print(msg)
" "$ts" "$CYCLE_PASSED" "$CYCLE_TOTAL" "$CYCLE_FAILED" "$CYCLE_RESULTS")"

    resp_json="$(python3 -c "
import json, time, urllib.request, urllib.error, sys

url = sys.argv[1]
body = sys.argv[2].encode('utf-8')
t0 = time.monotonic()
http_code = 0
err = ''
try:
    req = urllib.request.Request(
        url,
        data=body,
        method='POST',
        headers={
            'Content-Type': 'text/plain; charset=utf-8',
            'User-Agent': 'sonda_sintetica/1.0',
        },
    )
    with urllib.request.urlopen(req, timeout=10) as resp:
        http_code = resp.status
        resp.read(4096)
except urllib.error.HTTPError as e:
    http_code = e.code
    err = str(e)
except Exception as e:
    err = str(e)

elapsed_ms = round((time.monotonic() - t0) * 1000, 2)
print(json.dumps({'http_status': http_code, 'response_time_ms': elapsed_ms, 'error': err}))
" "${CHAT_LOCAL_URL}/apichat" "$summary")"

    read -r http_code latency_ms err < <(python3 -c "
import json, sys
p = json.loads(sys.argv[1])
print(p['http_status'], p['response_time_ms'], p['error'] or '')
" "$resp_json")

    if [[ "$http_code" == "200" ]]; then
        ok "[POST] /apichat -> HTTP ${http_code} (${latency_ms} ms) | ${summary}"
    else
        warn "[POST] /apichat -> HTTP ${http_code} (${latency_ms} ms, erro=${err})"
    fi
}

run_cycle() {
    local syn_token
    syn_token="$(get_syn_token || true)"

    CYCLE_TOTAL=0
    CYCLE_PASSED=0
    CYCLE_FAILED=0
    CYCLE_RESULTS=""

    ensure_location

    echo
    info "Executando checks e acionando runs nativas no OpenObserve..."

    # 1. HTTP / API - Endpoint REST do Chat
    process_check "$syn_token" \
        "Quantum Chat - API /apichat" \
        "http" \
        "http://${CHAT_DOCKER_HOST}:8080/apichat" \
        '{"method":"GET","expected_status":200,"timeout_secs":10}' \
        "Verifica disponibilidade da API REST do Quantum Chat" \
        "${CHAT_LOCAL_URL}/apichat" \
        "200"

    # 2. HTTP / API - Frontend
    process_check "$syn_token" \
        "Quantum Chat - Frontend /" \
        "http" \
        "http://${CHAT_DOCKER_HOST}:8080/" \
        '{"method":"GET","expected_status":200,"timeout_secs":10}' \
        "Verifica carregamento da pagina principal do Quantum Chat" \
        "${CHAT_LOCAL_URL}/" \
        "200"

    # 3. HTTP / API - Config do RUM
    process_check "$syn_token" \
        "Quantum Chat - RUM Config" \
        "http" \
        "http://${CHAT_DOCKER_HOST}:8080/rum-config.json" \
        '{"method":"GET","expected_status":200,"timeout_secs":10}' \
        "Verifica endpoint que expoe o clientToken publico de RUM" \
        "${CHAT_LOCAL_URL}/rum-config.json" \
        "200"

    # 4. Porta TCP - Quarkus Chat
    process_check "$syn_token" \
        "Quantum Chat - TCP 8080" \
        "tcp" \
        "${CHAT_DOCKER_HOST}:8080" \
        '{"port":8080,"timeout_secs":5}' \
        "Verifica se a porta 8080 do Quantum Chat esta acessivel" \
        "127.0.0.1:8080"

    # 5. Porta TCP - OpenObserve
    process_check "$syn_token" \
        "OpenObserve - TCP 5080" \
        "tcp" \
        "${O2_DOCKER_HOST}:5080" \
        '{"port":5080,"timeout_secs":5}' \
        "Verifica se a porta 5080 do OpenObserve esta acessivel" \
        "127.0.0.1:5080"

    # 6. POST /apichat com 1 chamada contendo o resumo do ciclo executado
    post_cycle_summary
}

show_status() {
    echo "=========================================="
    echo "    SYNTHETICS STATUS - OPENOBSERVE"
    echo "=========================================="
    o2_api GET "/api/${OPENOBSERVE_ORG}/synthetics" | python3 -c "
import sys, json
data = json.load(sys.stdin)
checks = data.get('checks', [])
print(f'Total de checks: {data.get(\"total\", len(checks))}')
for c in checks:
    ms = c.get(\"last_response_ms\")
    ms_str = f\"{ms}ms\" if ms is not None else \"-\"
    print(f'  - [{c.get(\"type\",\"?\").upper():4}] {c.get(\"name\")} | target={c.get(\"target\")} | status={c.get(\"status\")} | latency={ms_str} | id={c.get(\"id\")}')
"
    echo
    o2_api GET "/api/${OPENOBSERVE_ORG}/synthetics/locations" | python3 -c "
import sys, json
locs = json.load(sys.stdin).get('locations', [])
print(f'Locations ({len(locs)}):')
for l in locs:
    print(f'  - {l.get(\"id\")} ({l.get(\"kind\")}) pool={l.get(\"pool\")} checks={l.get(\"checks_count\")}')
"
    echo "=========================================="
}

clean_all() {
    info "Removendo checks com tag 'sonda_sintetica'..."
    local ids
    ids="$(o2_api GET "/api/${OPENOBSERVE_ORG}/synthetics" \
        | python3 -c "import sys,json; print('\n'.join(c['id'] for c in json.load(sys.stdin).get('checks',[]) if 'sonda_sintetica' in c.get('tags',[])))")"

    if [[ -n "$ids" ]]; then
        while IFS= read -r id; do
            [[ -z "$id" ]] && continue
            o2_api DELETE "/api/${OPENOBSERVE_ORG}/synthetics/${id}" >/dev/null || true
            ok "Check removido: ${id}"
        done <<< "$ids"
    else
        info "Nenhum check da sonda encontrado."
    fi

    info "Removendo location '${LOCATION_ID}'..."
    if o2_api DELETE "/api/${OPENOBSERVE_ORG}/synthetics/locations/${LOCATION_ID}" >/dev/null 2>&1; then
        ok "Location '${LOCATION_ID}' removida."
    else
        info "Location '${LOCATION_ID}' nao encontrada ou ja removida."
    fi
}

print_summary() {
    echo
    echo "=========================================="
    echo "     SONDA SINTETICA - OPCAO 1 (O2)"
    echo "=========================================="
    ok "Checks e runs acionados na tela nativa de Synthetics."
    ok "Resultados reais gravados no stream '${RESULTS_STREAM}'."
    echo
    warn "Aviso (OpenObserve v1.3.0 OSS):"
    echo "  Na listagem nativa de Synthetics, os checks exibem o status real"
    echo "  (passed/failed), last_check_at e last_response_ms lidos do stream"
    echo "  '${RESULTS_STREAM}'. Apenas as runs na tabela /runs ficam como 'pending'"
    echo "  porque jobs/lease exige AWS Lambda ou Enterprise. Consulta SQL:"
    echo "    SELECT synthetics_name, type, status, response_time_ms, http_status"
    echo "    FROM ${RESULTS_STREAM} ORDER BY _timestamp DESC LIMIT 20"
    echo
    echo "COMANDOS:"
    echo "  ./sonda_sintetica.sh --status      # Ver checks e locations"
    echo "  ./sonda_sintetica.sh --loop 60     # Rodar a cada 60s"
    echo "  ./sonda_sintetica.sh --clean       # Remover checks e location"
    echo "=========================================="
}

# ==========================================
# MAIN
# ==========================================

MODE="${1:-once}"
INTERVAL="${2:-60}"

check_deps

case "$MODE" in
    once)
        run_cycle
        print_summary
        ;;
    --loop)
        if ! [[ "$INTERVAL" =~ ^[0-9]+$ ]] || [[ "$INTERVAL" -lt 5 ]]; then
            error "Intervalo invalido: '${INTERVAL}'. Use um numero inteiro >= 5."
            exit 1
        fi
        info "Modo loop ativo (intervalo: ${INTERVAL}s). Ctrl+C para parar."
        while true; do
            run_cycle
            sleep "$INTERVAL"
        done
        ;;
    --status)
        show_status
        ;;
    --clean)
        clean_all
        ;;
    -h|--help)
        sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
        ;;
    *)
        error "Opcao desconhecida: ${MODE}"
        echo "Use: ./sonda_sintetica.sh [--loop [SECS] | --status | --clean | --help]"
        exit 1
        ;;
esac
