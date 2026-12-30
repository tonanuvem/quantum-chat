#!/usr/bin/env bash
#
# pipeline_run.sh
# Cria e gerencia pipelines de dados em tempo real (VRL) no OpenObserve v1.3.0
# com nomes e descricoes conceituais de AIOps e Observabilidade.
#
# Pipelines criados:
#   1. aiops_reducao_ruido_sintetico
#        synthetics_results -> fn_descarta_ruido_sintetico -> synthetics_reais
#   2. aiops_higiene_e_enriquecimento_logs
#        default -> fn_enriquece_e_filtra_logs -> logs_enriquecidos
#   (Futuro: aiops_telemetria_llm_observabilidade para chamadas ao Ollama)
#
# Uso:
#   ./pipeline_run.sh            # Cria ou atualiza funcoes VRL e pipelines
#   ./pipeline_run.sh --status   # Lista pipelines e funcoes VRL no OpenObserve
#   ./pipeline_run.sh --clean    # Remove os pipelines e funcoes criados pelo script
#

set -Eeuo pipefail

# ==========================================
# CONFIGURACOES
# ==========================================

OPENOBSERVE_URL="http://127.0.0.1:5080"
OPENOBSERVE_ORG="default"
OPENOBSERVE_EMAIL="quantum@fiap.com.br"
OPENOBSERVE_PASSWORD="Fiap@123"

# Nomes das tabelas de enriquecimento gerenciadas por este script
ET1_NAME="catalogo_servicos_aiops"
ET2_NAME="catalogo_checks_sla"
ET3_NAME="catalogo_custos_llm"

# Nomes dos pipelines e funcoes VRL gerenciados por este script
P1_NAME="aiops_reducao_ruido_sintetico"
P1_FUNC="fn_descarta_ruido_sintetico"
P1_SRC="synthetics_results"
P1_DST="synthetics_reais"

P2_NAME="aiops_higiene_e_enriquecimento_logs"
P2_FUNC="fn_enriquece_e_filtra_logs"
P2_SRC="default"
P2_DST="logs_enriquecidos"
P2_LLM_FUNC="fn_filtra_apenas_llm"
P2_LLM_DST="llm_observability"

P3_NAME="aiops_mascaramento_lgpd_e_ux"
P3_FUNC="fn_mascara_lgpd_e_ux"
P3_SRC="_rumdata"
P3_DST="rum_qualidade"

# ==========================================
# FUNCOES UTILITARIAS
# ==========================================

info()  { echo -e "\033[1;34m[INFO]\033[0m $*"; }
ok()    { echo -e "\033[1;32m[ OK ]\033[0m $*"; }
warn()  { echo -e "\033[1;33m[WARN]\033[0m $*"; }
error() { echo -e "\033[1;31m[ERRO]\033[0m $*" >&2; }

o2_api() {
    local method="$1"
    local path="$2"
    shift 2
    curl -sS --fail-with-body --max-time 10 \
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

upsert_function() {
    local name="$1"
    local vrl_code="$2"

    local exists
    exists="$(o2_api GET "/api/${OPENOBSERVE_ORG}/functions" \
        | python3 -c "import sys,json; items=json.load(sys.stdin).get('list',[]); print('yes' if any(f.get('name')==sys.argv[1] for f in items) else 'no')" "$name")"

    local payload
    payload="$(python3 -c "
import json, sys
print(json.dumps({
    'name': sys.argv[1],
    'function': sys.argv[2],
    'numArgs': 0,
    'transType': 0
}))
" "$name" "$vrl_code")"

    if [[ "$exists" == "yes" ]]; then
        o2_api PUT "/api/${OPENOBSERVE_ORG}/functions/${name}" -d "$payload" >/dev/null
        ok "Funcao VRL atualizada: ${name}"
    else
        o2_api POST "/api/${OPENOBSERVE_ORG}/functions" -d "$payload" >/dev/null
        ok "Funcao VRL criada: ${name}"
    fi
}

upsert_pipeline() {
    local name="$1"
    local description="$2"
    local src_stream="$3"
    local func_name="$4"
    local dst_stream="$5"
    local branch_func="${6:-}"
    local branch_dst="${7:-}"

    local existing_info existing_id existing_ver
    existing_info="$(o2_api GET "/api/${OPENOBSERVE_ORG}/pipelines" \
        | python3 -c "import sys,json; items=json.load(sys.stdin).get('list',[]); p=next((x for x in items if x.get('name')==sys.argv[1]), None); print(f\"{p.get('pipeline_id','')}|{p.get('version','')}\" if p else '|')" "$name")"
    existing_id="${existing_info%%|*}"
    existing_ver="${existing_info##*|}"

    local payload
    payload="$(python3 -c "
import json, sys

name, desc, org, src, fn, dst, bfn, bdst, pid, pver = sys.argv[1:11]
n_in = f'{name}_in'
n_fn = f'{name}_fn'
n_out = f'{name}_out'

nodes = [
    {
        'id': n_in,
        'io_type': 'input',
        'position': {'x': 100.0, 'y': 160.0},
        'data': {
            'node_type': 'stream',
            'org_id': org,
            'stream_name': src,
            'stream_type': 'logs'
        }
    },
    {
        'id': n_fn,
        'io_type': 'default',
        'position': {'x': 420.0, 'y': 160.0},
        'data': {
            'node_type': 'function',
            'name': fn,
            'after_flatten': True
        }
    },
    {
        'id': n_out,
        'io_type': 'output',
        'position': {'x': 740.0, 'y': 100.0},
        'data': {
            'node_type': 'stream',
            'org_id': org,
            'stream_name': dst,
            'stream_type': 'logs'
        }
    }
]
edges = [
    {'id': f'e{n_in}-{n_fn}', 'source': n_in, 'target': n_fn},
    {'id': f'e{n_fn}-{n_out}', 'source': n_fn, 'target': n_out}
]

if bfn and bdst:
    n_bfn = f'{name}_bfn'
    n_bout = f'{name}_bout'
    nodes.append({
        'id': n_bfn,
        'io_type': 'default',
        'position': {'x': 640.0, 'y': 260.0},
        'data': {
            'node_type': 'function',
            'name': bfn,
            'after_flatten': True
        }
    })
    nodes.append({
        'id': n_bout,
        'io_type': 'output',
        'position': {'x': 940.0, 'y': 260.0},
        'data': {
            'node_type': 'stream',
            'org_id': org,
            'stream_name': bdst,
            'stream_type': 'logs'
        }
    })
    edges.append({'id': f'e{n_fn}-{n_bfn}', 'source': n_fn, 'target': n_bfn})
    edges.append({'id': f'e{n_bfn}-{n_bout}', 'source': n_bfn, 'target': n_bout})

doc = {
    'name': name,
    'description': desc,
    'org': org,
    'enabled': True,
    'kind': 'user',
    'source': {
        'source_type': 'realtime',
        'org_id': org,
        'stream_name': src,
        'stream_type': 'logs'
    },
    'nodes': nodes,
    'edges': edges
}
if pid:
    doc['pipeline_id'] = pid
if pver != '':
    doc['version'] = int(pver)
print(json.dumps(doc))
" "$name" "$description" "$OPENOBSERVE_ORG" "$src_stream" "$func_name" "$dst_stream" "$branch_func" "$branch_dst" "$existing_id" "$existing_ver")"

    if [[ -n "$existing_id" ]]; then
        o2_api PUT "/api/${OPENOBSERVE_ORG}/pipelines" -d "$payload" >/dev/null
        ok "Pipeline atualizado: ${name} (${src_stream} -> ${func_name} -> ${dst_stream}) [id=${existing_id}]"
    else
        local created_id
        created_id="$(o2_api POST "/api/${OPENOBSERVE_ORG}/pipelines" -d "$payload" \
            | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('pipeline_id') or d.get('data',{}).get('pipeline_id',''))")"
        ok "Pipeline criado: ${name} (${src_stream} -> ${func_name} -> ${dst_stream}) [id=${created_id:-ok}]"
    fi
}

upsert_enrichment_table() {
    local table_name="$1"
    local csv_content="$2"
    local tmp_csv
    tmp_csv="$(mktemp)"
    printf '%s\n' "$csv_content" > "$tmp_csv"

    curl -sS --fail-with-body --max-time 15 \
        -u "${OPENOBSERVE_EMAIL}:${OPENOBSERVE_PASSWORD}" \
        -X POST \
        -F "file=@${tmp_csv};filename=${table_name}.csv;type=text/csv" \
        "${OPENOBSERVE_URL}/api/${OPENOBSERVE_ORG}/enrichment_tables/${table_name}" >/dev/null
    rm -f "$tmp_csv"
    ok "Tabela de enriquecimento salva: ${table_name}"
}

# ==========================================
# APPLY
# ==========================================

apply_all() {
    info "Aplicando tabelas de enriquecimento, funcoes VRL e pipelines de AIOps..."

    # 0. Tabelas de Enriquecimento (CMDB e SLA)
    local csv_servicos
    read -r -d '' csv_servicos <<'EOF' || true
origem,servico_negocio,time_responsavel,criticidade,sla_alvo_pct,centro_custo,runbook
quantum-chat,Chat em Tempo Real,Squad Aplicacoes,ALTA,99.9,CC-101,https://wiki.lab/runbook/chat
ubuntu_syslog,Host Ubuntu (SO),Time Infraestrutura,MEDIA,99.5,CC-201,https://wiki.lab/runbook/linux
ubuntu_auth,Seguranca SSH/Auth,Time SecOps,ALTA,99.9,CC-301,https://wiki.lab/runbook/auth
docker_container,Runtime de Containers,Time Plataforma,MEDIA,99.5,CC-202,https://wiki.lab/runbook/docker
EOF
    upsert_enrichment_table "$ET1_NAME" "$csv_servicos"

    local csv_checks
    read -r -d '' csv_checks <<'EOF' || true
synthetics_name,jornada,criticidade,limite_latencia_ms,equipe_oncall
Quantum Chat - API /apichat,Envio e leitura de mensagens,ALTA,200,Squad Aplicacoes
Quantum Chat - Frontend /,Acesso inicial ao chat,ALTA,500,Squad Frontend
Quantum Chat - RUM Config,Telemetria de experiencia (RUM),BAIXA,300,Time Observabilidade
Quantum Chat - TCP 8080,Conectividade da API,ALTA,50,Time Plataforma
OpenObserve - TCP 5080,Conectividade do O2,MEDIA,50,Time Observabilidade
EOF
    upsert_enrichment_table "$ET2_NAME" "$csv_checks"

    local csv_llm
    read -r -d '' csv_llm <<'EOF' || true
model_name,familia,parametros_b,tier,custo_in_1k_usd,custo_out_1k_usd
gemma2:2b,Google Gemma 2,2.6,leve,0.0001,0.0002
phi4-mini,Microsoft Phi-4,3.8,medio,0.0003,0.0006
phi4-mini:latest,Microsoft Phi-4,3.8,medio,0.0003,0.0006
deepseek-r1:7b,DeepSeek R1,7.6,pesado_reasoning,0.0006,0.0020
EOF
    upsert_enrichment_table "$ET3_NAME" "$csv_llm"

    echo

    # 1. Pipeline: AIOps - Reducao de Ruido em Monitoramento Sintetico
    local vrl_p1
    read -r -d '' vrl_p1 <<'EOF' || true
# AIOps - Reducao de Ruido: descarta falhas falsas de dispatch do agendador OSS
# (sem AWS Lambda/Enterprise nenhuma sonda reivindica os jobs agendados)
if exists(.error_source) && string!(.error_source) == "dispatch" {
    abort
}

# Enriquecimento com catalogo_checks_sla (jornada, criticidade, limite SLA e on-call)
if exists(.synthetics_name) {
    sla, err = get_enrichment_table_record("catalogo_checks_sla", {"synthetics_name": string!(.synthetics_name)})
    if err == null {
        .jornada = sla.jornada
        .criticidade = sla.criticidade
        .equipe_oncall = sla.equipe_oncall
        lim = to_float(sla.limite_latencia_ms) ?? 0.0
        .limite_latencia_ms = lim
        rt = to_float(.response_time_ms) ?? 0.0
        .sla_violado = (lim > 0.0 && rt > lim)
    }
}

.pipeline_stage = "aiops_reducao_ruido_sintetico"
.
EOF
    upsert_function "$P1_FUNC" "$vrl_p1"
    upsert_pipeline "$P1_NAME" \
        "AIOps - Reducao de Ruido: filtra erros falsos de dispatch do agendador OSS em synthetics_results, enriquece com catalogo_checks_sla e grava medicoes reais em synthetics_reais." \
        "$P1_SRC" "$P1_FUNC" "$P1_DST"

    echo

    # 2. Pipeline: AIOps - Higiene e Enriquecimento Semantico de Logs
    local vrl_p2
    read -r -d '' vrl_p2 <<'EOF' || true
# AIOps - FinOps & Reducao de Ruido: descarta linhas repetitivas de kernel audit (AppArmor)
if exists(.body) && contains(string!(.body), "kernel: audit: type=1400") {
    abort
}

# Enriquecimento Semantico: identifica a origem do log
.origem = "outros"
if exists(.log_file_name) {
    fname = string!(.log_file_name)
    if fname == "syslog" {
        .origem = "ubuntu_syslog"
    } else if fname == "auth.log" {
        .origem = "ubuntu_auth"
    } else if exists(.log_file_path) && contains(string!(.log_file_path), "/var/lib/docker/containers/") {
        .origem = "docker_container"
    }
}
if exists(.service_name) {
    .origem = string!(.service_name)
}

# Enriquecimento com catalogo_servicos_aiops (CMDB, ownership, criticidade e runbook)
svc, err = get_enrichment_table_record("catalogo_servicos_aiops", {"origem": .origem})
if err == null {
    .servico_negocio = svc.servico_negocio
    .time_responsavel = svc.time_responsavel
    .criticidade = svc.criticidade
    .sla_alvo_pct = svc.sla_alvo_pct
    .centro_custo = svc.centro_custo
    .runbook = svc.runbook
}

# Normalizacao de Severidade para correlacao e alertas AIOps
if !exists(.severity) && exists(.body) {
    msg = downcase(string!(.body))
    if contains(msg, "error") || contains(msg, "exception") || contains(msg, "fatal") || contains(msg, "failed") {
        .severity = "ERROR"
    } else if contains(msg, "warn") {
        .severity = "WARN"
    } else {
        .severity = "INFO"
    }
}

# AIOps - LLM Observability & FinOps for AI: extrai metricas dos logs OTel do Quarkus
# (apenas do log estruturado nativo do Quarkus, evitando duplicacao com filelog/docker)
if exists(.service_name) && string!(.service_name) == "quantum-chat" && exists(.body) {
    raw_body = string!(.body)
    if starts_with(raw_body, "event=llm_") {
        kv, kverr = parse_key_value(raw_body)
        if kverr == null && exists(kv.event) {
            .llm_event = string!(kv.event)
            .llm_model = string(kv.model) ?? "unknown"
            .llm_status = string(kv.status) ?? "unknown"
            .llm_response_length = string(kv.response_length) ?? ""
            .llm_prompt_version = string(kv.prompt_version) ?? ""
            .llm_guardrail_action = string(kv.guardrail_action) ?? "allow"
            .llm_guardrail_reason = string(kv.guardrail_reason) ?? "none"
            .llm_feedback_score = to_int(kv.score) ?? 0
            .llm_target_trace_id = string(kv.target_trace_id) ?? ""
            .llm_changed_by = string(kv.changed_by) ?? ""
            .llm_config_diff = string(kv.config_diff) ?? ""
            .llm_capture_content = string(kv.capture_content) ?? ""
            .llm_guardrails_enabled = string(kv.guardrails_enabled) ?? ""
            .llm_ttft_ms = to_float(kv.ttft_ms) ?? 0.0
            .llm_total_ms = to_float(kv.total_ms) ?? 0.0
            .llm_load_ms = to_float(kv.load_ms) ?? 0.0
            .llm_input_tokens = to_int(kv.input_tokens) ?? 0
            .llm_output_tokens = to_int(kv.output_tokens) ?? 0
            .llm_tok_per_sec = to_float(kv.tok_per_sec) ?? 0.0

            cost, cerr = get_enrichment_table_record("catalogo_custos_llm", {"model_name": .llm_model})
            if cerr == null {
                .llm_familia = cost.familia
                .llm_parametros_b = to_float(cost.parametros_b) ?? 0.0
                .llm_tier = cost.tier
                cin = to_float(cost.custo_in_1k_usd) ?? 0.0
                cout = to_float(cost.custo_out_1k_usd) ?? 0.0
                .llm_custo_estimado_usd = ((to_float(.llm_input_tokens) / 1000.0) * cin) + ((to_float(.llm_output_tokens) / 1000.0) * cout)
            }
        }
    }
}

.pipeline_stage = "aiops_higiene_e_enriquecimento_logs"
.
EOF
    upsert_function "$P2_FUNC" "$vrl_p2"

    local vrl_llm_branch
    read -r -d '' vrl_llm_branch <<'EOF' || true
# Branch LLM Observability: roteia apenas eventos estruturados event=llm_* para llm_observability
if !exists(.llm_event) {
    abort
}
.pipeline_stage = "aiops_telemetria_llm_observabilidade"
.
EOF
    upsert_function "$P2_LLM_FUNC" "$vrl_llm_branch"

    upsert_pipeline "$P2_NAME" \
        "AIOps - Higiene, Enriquecimento CMDB e Branch LLM Observability: remove kernel audit, classifica origem, enriquece com catalogo_servicos_aiops/catalogo_custos_llm e roteia eventos llm_* para llm_observability." \
        "$P2_SRC" "$P2_FUNC" "$P2_DST" "$P2_LLM_FUNC" "$P2_LLM_DST"

    echo

    # 3. Pipeline: AIOps - Mascaramento LGPD & Qualidade UX no _rumdata
    local vrl_p3
    read -r -d '' vrl_p3 <<'EOF' || true
# Anonimizacao simples de IPv4 (LGPD - minimizacao de dados pessoais)
if exists(.ip) {
    parts = split(string!(.ip), ".")
    if length(parts) == 4 {
        .ip = string!(parts[0]) + "." + string!(parts[1]) + "." + string!(parts[2]) + ".0"
    }
    .lgpd_ip_mascarado = true
} else {
    .lgpd_ip_mascarado = false
}

# Feature engineering de UX para AIOps (INP > 200ms, frustracao ou erro JS)
inp_ms = (to_float(.view_interaction_to_next_paint) ?? 0.0) / 1000000.0
frust = to_int(.view_frustration_count) ?? 0
errs = to_int(.view_error_count) ?? 0
.inp_ms = inp_ms
.ux_alerta = (frust > 0 || errs > 0 || inp_ms > 200.0)
.pipeline_stage = "aiops_mascaramento_lgpd_e_ux"
.
EOF
    upsert_function "$P3_FUNC" "$vrl_p3"
    upsert_pipeline "$P3_NAME" \
        "AIOps - Mascaramento LGPD & Qualidade UX: anonimiza IPv4 em _rumdata, calcula inp_ms e sinaliza ux_alerta em rum_qualidade." \
        "$P3_SRC" "$P3_FUNC" "$P3_DST"

    echo
    echo "=========================================="
    echo "     PIPELINES AIOPS - OPENOBSERVE"
    echo "=========================================="
    ok "Tabelas de enriquecimento e pipelines ativos (real-time)."
    echo "  Tabelas: ${ET1_NAME}, ${ET2_NAME}, ${ET3_NAME}"
    echo "  1) ${P1_NAME}: ${P1_SRC} -> ${P1_DST}"
    echo "  2) ${P2_NAME}: ${P2_SRC} -> ${P2_DST} (+ branch ${P2_LLM_DST})"
    echo "  3) ${P3_NAME}: ${P3_SRC} -> ${P3_DST}"
    echo
    info "Nota didatica: os streams originais (${P1_SRC} e ${P2_SRC}) continuam"
    echo "  preservados, permitindo comparar o volume bruto vs. filtrado."
    echo
    echo "COMANDOS:"
    echo "  ./pipeline_run.sh --status   # Ver tabelas, pipelines e funcoes VRL"
    echo "  ./pipeline_run.sh --clean    # Remover pipelines, funcoes e tabelas"
    echo "=========================================="
}

# ==========================================
# STATUS & CLEAN
# ==========================================

show_status() {
    echo "=========================================="
    echo "     PIPELINES & VRL - OPENOBSERVE"
    echo "=========================================="
    o2_api GET "/api/${OPENOBSERVE_ORG}/pipelines" | python3 -c "
import sys, json
items = json.load(sys.stdin).get('list', [])
print(f'Pipelines ({len(items)}):')
for p in items:
    src = p.get('source', {}).get('stream_name', '?')
    outs = [n.get('data',{}).get('stream_name','?') for n in p.get('nodes',[]) if n.get('io_type')=='output']
    dst = ','.join(outs) if outs else '-'
    print(f\"  - {p.get('name')} | enabled={p.get('enabled')} | {src} -> {dst} | id={p.get('pipeline_id')}\")
"
    echo
    o2_api GET "/api/${OPENOBSERVE_ORG}/functions" | python3 -c "
import sys, json
items = json.load(sys.stdin).get('list', [])
print(f'Funcoes VRL ({len(items)}):')
for f in items:
    print(f\"  - {f.get('name')}\")
"
    echo
    o2_api GET "/api/${OPENOBSERVE_ORG}/streams?type=enrichment_tables" | python3 -c "
import sys, json
items = json.load(sys.stdin).get('list', [])
print(f'Tabelas de Enriquecimento ({len(items)}):')
for t in items:
    print(f\"  - {t.get('name')}\")
"
    echo "=========================================="
}

clean_all() {
    local p_name f_name et_name pid
    for p_name in "$P1_NAME" "$P2_NAME" "$P3_NAME"; do
        pid="$(o2_api GET "/api/${OPENOBSERVE_ORG}/pipelines" \
            | python3 -c "import sys,json; items=json.load(sys.stdin).get('list',[]); print(next((p.get('pipeline_id','') for p in items if p.get('name')==sys.argv[1]), ''))" "$p_name")"
        if [[ -n "$pid" ]]; then
            o2_api DELETE "/api/${OPENOBSERVE_ORG}/pipelines/${pid}" >/dev/null || true
            ok "Pipeline removido: ${p_name} (${pid})"
        else
            info "Pipeline '${p_name}' nao encontrado."
        fi
    done

    for f_name in "$P1_FUNC" "$P2_FUNC" "$P2_LLM_FUNC" "$P3_FUNC"; do
        if o2_api DELETE "/api/${OPENOBSERVE_ORG}/functions/${f_name}" >/dev/null 2>&1; then
            ok "Funcao VRL removida: ${f_name}"
        else
            info "Funcao VRL '${f_name}' nao encontrada."
        fi
    done

    for et_name in "$ET1_NAME" "$ET2_NAME" "$ET3_NAME"; do
        if o2_api DELETE "/api/${OPENOBSERVE_ORG}/streams/${et_name}?type=enrichment_tables" >/dev/null 2>&1; then
            ok "Tabela de enriquecimento removida: ${et_name}"
        else
            info "Tabela de enriquecimento '${et_name}' nao encontrada."
        fi
    done
}

# ==========================================
# MAIN
# ==========================================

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
        sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
        ;;
    *)
        error "Opcao desconhecida: ${MODE}"
        echo "Use: ./pipeline_run.sh [--status | --clean | --help]"
        exit 1
        ;;
esac
