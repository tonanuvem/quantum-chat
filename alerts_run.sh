#!/usr/bin/env bash
#
# alerts_run.sh
# Cria destino de alerta para Microsoft Teams (template prebuilt_msteams) e
# alertas de AIOps, Governanca/Guardrails, Qualidade LLM e SLA Sintetico
# no OpenObserve v1.3.0.
#
# Uso:
#   ./alerts_run.sh                                          # Cria destino placeholder + alertas
#   TEAMS_WEBHOOK_URL="https://..." ./alerts_run.sh          # Liga ao webhook real do Microsoft Teams
#   ./alerts_run.sh --status                                 # Lista destinos e alertas
#   ./alerts_run.sh --clean                                  # Remove alertas e destino criados aqui
#

set -Eeuo pipefail

# ==========================================
# CONFIGURACOES
# ==========================================

OPENOBSERVE_URL="http://127.0.0.1:5080"
OPENOBSERVE_ORG="default"
OPENOBSERVE_EMAIL="quantum@fiap.com.br"
OPENOBSERVE_PASSWORD="Fiap@123"

DEST_NAME="teams_aiops_webhook"
DEST_TEMPLATE="prebuilt_msteams"
TEAMS_WEBHOOK_URL="${TEAMS_WEBHOOK_URL:-https://YOUR_ORG.webhook.office.com/webhookb2/REPLACE_ME}"

ALERT_NAMES=(
    "aiops_alerta_guardrail_bloqueio"
    "aiops_alerta_ttft_alto"
    "aiops_alerta_feedback_negativo"
    "aiops_alerta_sla_sintetico"
    "aiops_alerta_governanca_risco"
)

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
    curl -sS --fail-with-body --max-time 15 \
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

upsert_destination() {
    local exists
    exists="$(o2_api GET "/api/${OPENOBSERVE_ORG}/alerts/destinations" \
        | python3 -c "import sys,json; items=json.load(sys.stdin); items=items if isinstance(items,list) else items.get('list',[]); print('yes' if any(d.get('name')==sys.argv[1] for d in items) else 'no')" "$DEST_NAME")"

    local payload
    payload="$(python3 -c "
import json, sys
print(json.dumps({
    'name': sys.argv[1],
    'url': sys.argv[2],
    'method': 'post',
    'skip_tls_verify': False,
    'headers': {'Content-Type': 'application/json'},
    'template': sys.argv[3],
    'emails': [],
    'type': 'http',
    'output_format': 'json'
}))
" "$DEST_NAME" "$TEAMS_WEBHOOK_URL" "$DEST_TEMPLATE")"

    if [[ "$exists" == "yes" ]]; then
        o2_api PUT "/api/${OPENOBSERVE_ORG}/alerts/destinations/${DEST_NAME}" -d "$payload" >/dev/null
        ok "Destino Teams atualizado: ${DEST_NAME}"
    else
        o2_api POST "/api/${OPENOBSERVE_ORG}/alerts/destinations" -d "$payload" >/dev/null
        ok "Destino Teams criado: ${DEST_NAME} (template=${DEST_TEMPLATE})"
    fi

    if [[ "$TEAMS_WEBHOOK_URL" == *"REPLACE_ME"* ]]; then
        warn "URL placeholder ativa. Para enviar de verdade ao Teams, rode:"
        echo "  TEAMS_WEBHOOK_URL='https://seu-webhook-teams' ./alerts_run.sh"
    fi
}

upsert_alert() {
    local name="$1"
    local stream_name="$2"
    local description="$3"
    local sql="$4"
    local threshold="$5"

    local existing_id
    existing_id="$(o2_api GET "/api/v2/${OPENOBSERVE_ORG}/alerts" \
        | python3 -c "import sys,json; items=json.load(sys.stdin).get('list',[]); print(next(((a.get('alert_id') or a.get('id','')) for a in items if a.get('name')==sys.argv[1]), ''))" "$name")"

    local payload
    payload="$(python3 -c "
import json, sys
name, stream, desc, sql, threshold, dest = sys.argv[1:7]
print(json.dumps({
    'name': name,
    'description': desc,
    'stream_type': 'logs',
    'stream_name': stream,
    'is_real_time': False,
    'enabled': True,
    'query_condition': {
        'type': 'sql',
        'conditions': [],
        'sql': sql,
        'aggregation': None,
        'vrl_function': None,
        'search_event_type': 'alerts'
    },
    'trigger_condition': {
        'period': 5,
        'operator': '>=',
        'threshold': int(threshold),
        'frequency': 5,
        'frequency_type': 'minutes',
        'silence': 10,
        'timezone': 'America/Sao_Paulo'
    },
    'destinations': [dest],
    'row_template': '',
    'row_template_type': 'String',
    'org_id': 'default',
    'folder_id': 'default'
}))
" "$name" "$stream_name" "$description" "$sql" "$threshold" "$DEST_NAME")"

    if [[ -n "$existing_id" ]]; then
        o2_api PUT "/api/v2/${OPENOBSERVE_ORG}/alerts/${existing_id}" -d "$payload" >/dev/null
        ok "Alerta atualizado: ${name} [id=${existing_id}]"
    else
        local created_id
        created_id="$(o2_api POST "/api/v2/${OPENOBSERVE_ORG}/alerts" -d "$payload" \
            | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('alert_id') or d.get('id',''))")"
        ok "Alerta criado: ${name} [id=${created_id:-ok}]"
    fi
}

apply_all() {
    info "Configurando destino Microsoft Teams e alertas AIOps no OpenObserve..."
    upsert_destination
    echo

    # 1. Guardrail: bloqueio de prompt injection
    upsert_alert \
        "aiops_alerta_guardrail_bloqueio" \
        "llm_observability" \
        "AIOps/Seguranca: alerta imediato quando o guardrail bloqueia tentativa de prompt injection." \
        "SELECT COUNT(*) AS total FROM llm_observability WHERE llm_event = 'llm_guardrail' AND llm_guardrail_action = 'block_injection'" \
        "1"

    # 2. Latencia TTFT alta (> 15s)
    upsert_alert \
        "aiops_alerta_ttft_alto" \
        "llm_observability" \
        "LLM Observability: TTFT acima de 15 segundos (degradacao ou saturacao de CPU no Ollama)." \
        "SELECT COUNT(*) AS total FROM llm_observability WHERE llm_event = 'llm_generate' AND llm_ttft_ms > 15000" \
        "1"

    # 3. Feedback negativo do usuario
    upsert_alert \
        "aiops_alerta_feedback_negativo" \
        "llm_observability" \
        "Qualidade LLM: usuario marcou resposta como negativa (thumbs down)." \
        "SELECT COUNT(*) AS total FROM llm_observability WHERE llm_event = 'llm_feedback' AND llm_feedback_score = -1" \
        "1"

    # 4. Violacao de SLA nos checks sinteticos
    upsert_alert \
        "aiops_alerta_sla_sintetico" \
        "synthetics_reais" \
        "SRE/Synthetics: falha ou violacao de limite de latencia em check sintetico real." \
        "SELECT COUNT(*) AS total FROM synthetics_reais WHERE sla_violado = true OR status = 'failed'" \
        "1"

    # 5. Mudanca de risco na governanca em runtime (guardrails desligados)
    upsert_alert \
        "aiops_alerta_governanca_risco" \
        "llm_observability" \
        "Governanca/Seguranca: alerta quando guardrails sao desligados em runtime via modal." \
        "SELECT COUNT(*) AS total FROM llm_observability WHERE llm_event = 'llm_config_change' AND llm_guardrails_enabled = 'false'" \
        "1"

    echo
    show_status
}

show_status() {
    echo "=========================================="
    echo "     ALERTAS & TEAMS - OPENOBSERVE"
    echo "=========================================="
    o2_api GET "/api/${OPENOBSERVE_ORG}/alerts/destinations" | python3 -c "
import sys, json
items = json.load(sys.stdin)
items = items if isinstance(items, list) else items.get('list', [])
print(f'Destinos ({len(items)}):')
for d in items:
    print(f\"  - {d.get('name')} | template={d.get('template')} | url={d.get('url')}\")
"
    echo
    o2_api GET "/api/v2/${OPENOBSERVE_ORG}/alerts" | python3 -c "
import sys, json, urllib.request, base64
base, org, user, pwd = sys.argv[1:5]
auth = base64.b64encode(f'{user}:{pwd}'.encode()).decode()
items = json.load(sys.stdin).get('list', [])
print(f'Alertas ({len(items)}):')
for a in items:
    aid = a.get('alert_id') or a.get('id', '')
    dests = a.get('destinations')
    if dests is None and aid:
        try:
            req = urllib.request.Request(f'{base}/api/v2/{org}/alerts/{aid}', headers={'Authorization': f'Basic {auth}'})
            with urllib.request.urlopen(req, timeout=10) as r:
                dests = json.loads(r.read().decode()).get('destinations')
        except Exception:
            dests = None
    outcome = a.get('last_outcome') or 'n/a'
    print(f\"  - {a.get('name')} | id={aid} | enabled={a.get('enabled')} | stream={a.get('stream_name')} | dests={dests} | outcome={outcome}\")
" "$OPENOBSERVE_URL" "$OPENOBSERVE_ORG" "$OPENOBSERVE_EMAIL" "$OPENOBSERVE_PASSWORD"
    echo "=========================================="
}

clean_all() {
    local name aids aid
    for name in "${ALERT_NAMES[@]}"; do
        aids="$(o2_api GET "/api/v2/${OPENOBSERVE_ORG}/alerts" \
            | python3 -c "import sys,json; items=json.load(sys.stdin).get('list',[]); print(' '.join((a.get('alert_id') or a.get('id','')) for a in items if a.get('name')==sys.argv[1]))" "$name")"
        if [[ -n "$aids" ]]; then
            for aid in $aids; do
                o2_api DELETE "/api/v2/${OPENOBSERVE_ORG}/alerts/${aid}" >/dev/null || true
                ok "Alerta removido: ${name} (${aid})"
            done
        else
            info "Alerta '${name}' nao encontrado."
        fi
    done

    if o2_api DELETE "/api/${OPENOBSERVE_ORG}/alerts/destinations/${DEST_NAME}" >/dev/null 2>&1; then
        ok "Destino removido: ${DEST_NAME}"
    else
        info "Destino '${DEST_NAME}' nao encontrado."
    fi
}

MODE="${1:-apply}"
check_deps

case "$MODE" in
    apply)
        apply_all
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
        echo "Use: ./alerts_run.sh [--status | --clean | --help]"
        exit 1
        ;;
esac
