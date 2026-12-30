#!/usr/bin/env bash
#
# dashboard_run.sh
# Cria ou atualiza o dashboard comparativo no OpenObserve v1.3.0:
#   "AIOps Lab - Comparativo Baseline vs. Ollama"
#
# Abas:
#   1. Comparativo LLM & FinOps (llm_observability: TTFT, total, tok/s, cold start, custo)
#   2. Impacto na Infra (CPU/RAM por container, latencia sintetica, logs enriquecidos)
#   3. Governanca & LGPD (metricas agregadas de traces sem expor conteudo de prompts/respostas)
#
# Uso:
#   ./dashboard_run.sh            # Cria ou atualiza o dashboard
#   ./dashboard_run.sh --status   # Lista dashboards no OpenObserve
#   ./dashboard_run.sh --clean    # Remove o dashboard criado por este script
#

set -Eeuo pipefail

# ==========================================
# CONFIGURACOES
# ==========================================

OPENOBSERVE_URL="http://127.0.0.1:5080"
OPENOBSERVE_ORG="default"
OPENOBSERVE_EMAIL="quantum@fiap.com.br"
OPENOBSERVE_PASSWORD="Fiap@123"

DASHBOARD_TITLE="AIOps Lab - Comparativo Baseline vs. Ollama"
DASHBOARD_DESC="Visao comparativa dos 3 tiers de modelos Ollama (gemma2:2b, phi4-mini, deepseek-r1:7b) e impacto na infraestrutura antes vs. depois."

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

find_dashboard_id() {
    o2_api GET "/api/${OPENOBSERVE_ORG}/dashboards" \
        | python3 -c "
import sys, json
title = sys.argv[1]
items = json.load(sys.stdin).get('dashboards', [])
for d in items:
    v5 = d.get('v5') or d
    if v5.get('title') == title:
        print(v5.get('dashboardId', ''))
        break
" "$DASHBOARD_TITLE"
}

apply_dashboard() {
    local existing_id
    existing_id="$(find_dashboard_id)"

    local payload
    payload="$(python3 -c "
import json, sys, datetime

title, desc = sys.argv[1], sys.argv[2]

def base_config(unit='default', decimals=1.0, show_legends=True, legend_pos='bottom'):
    return {
        'show_legends': show_legends,
        'legends_position': legend_pos,
        'unit': unit,
        'decimals': decimals,
        'line_thickness': 1.8,
        'step_value': '0',
        'top_results_others': False,
        'axis_border_show': True,
        'label_option': {'rotate': 0.0},
        'show_symbol': False,
        'line_interpolation': 'smooth',
        'legend_width': {'unit': 'px'},
        'base_map': {'type': 'osm'},
        'map_type': {'type': 'world'},
        'map_view': {'zoom': 1.0, 'lat': 0.0, 'lng': 0.0},
        'map_symbol_style': {'size': 'by Value', 'size_by_value': {'min': 1.0, 'max': 100.0}, 'size_fixed': 2.0},
        'drilldown': [],
        'mark_line': [],
        'override_config': [],
        'connect_nulls': False,
        'no_value_replacement': '',
        'wrap_table_cells': False,
        'table_transpose': False,
        'table_dynamic_columns': False,
        'color': {'mode': 'palette-classic', 'fixedColor': [], 'seriesBy': 'last'},
        'trellis': {'layout': None, 'num_of_columns': 1}
    }

def fld(label, alias, column=None):
    return {
        'label': label,
        'alias': alias,
        'column': column or alias,
        'color': None,
        'isDerived': False
    }

def sql_panel(pid, idx, ptype, ptitle, pdesc, sql, stream, x, y, w, h,
              x_fields=None, y_fields=None, breakdown_fields=None,
              unit='default', decimals=1.0, stream_type='logs', dynamic_cols=False):
    cfg = base_config(unit=unit, decimals=decimals, show_legends=(ptype != 'table'))
    cfg['table_dynamic_columns'] = dynamic_cols
    return {
        'id': pid,
        'type': ptype,
        'title': ptitle,
        'description': pdesc,
        'config': cfg,
        'queryType': 'sql',
        'queries': [{
            'query': sql,
            'vrlFunctionQuery': '',
            'customQuery': True,
            'fields': {
                'stream': stream,
                'stream_type': stream_type,
                'x': x_fields or [],
                'y': y_fields or [],
                'z': [],
                'breakdown': breakdown_fields or [],
                'filter': {'filterType': 'group', 'logicalOperator': 'AND', 'conditions': []}
            },
            'config': {
                'promql_legend': '',
                'layer_type': 'scatter',
                'weight_fixed': 1.0,
                'limit': 0.0,
                'min': 0.0,
                'max': 0.0,
                'time_shift': []
            }
        }],
        'layout': {'x': x, 'y': y, 'w': w, 'h': h, 'i': idx},
        'htmlContent': '',
        'markdownContent': '',
        'customChartContent': ''
    }

def promql_panel(pid, idx, ptype, ptitle, pdesc, query, stream, legend, x, y, w, h, unit='default', decimals=1.0):
    return {
        'id': pid,
        'type': ptype,
        'title': ptitle,
        'description': pdesc,
        'config': base_config(unit=unit, decimals=decimals, show_legends=True),
        'queryType': 'promql',
        'queries': [{
            'query': query,
            'vrlFunctionQuery': '',
            'customQuery': True,
            'fields': {
                'stream': stream,
                'stream_type': 'metrics',
                'x': [], 'y': [], 'z': [], 'breakdown': [],
                'filter': {'filterType': 'group', 'logicalOperator': 'AND', 'conditions': []}
            },
            'config': {
                'promql_legend': legend,
                'layer_type': 'scatter',
                'weight_fixed': 1.0,
                'limit': 0.0,
                'min': 0.0,
                'max': 0.0,
                'time_shift': []
            }
        }],
        'layout': {'x': x, 'y': y, 'w': w, 'h': h, 'i': idx},
        'htmlContent': '',
        'markdownContent': '',
        'customChartContent': ''
    }

tab_llm = {
    'tabId': 'llm_comparativo',
    'name': 'Comparativo LLM & FinOps',
    'panels': [
        sql_panel(
            'llm_tbl_comp', 1, 'table',
            'Tabela Comparativa dos 3 Modelos (Ollama)',
            'Metricas consolidadas de inferencia quente (event=llm_generate) por modelo, familia e tier.',
            \"SELECT llm_model AS modelo, llm_familia AS familia, llm_tier AS tier, COUNT(*) AS chamadas, ROUND(AVG(llm_ttft_ms), 0) AS ttft_medio_ms, ROUND(AVG(llm_total_ms), 0) AS total_medio_ms, ROUND(AVG(llm_load_ms), 0) AS load_medio_ms, SUM(llm_input_tokens) AS tokens_in, SUM(llm_output_tokens) AS tokens_out, ROUND(AVG(llm_tok_per_sec), 2) AS tok_s_medio, ROUND(SUM(llm_custo_estimado_usd), 6) AS custo_usd FROM llm_observability WHERE llm_event = 'llm_generate' GROUP BY llm_model, llm_familia, llm_tier ORDER BY total_medio_ms ASC\",
            'llm_observability', 0, 0, 48, 9,
            x_fields=[
                fld('Modelo', 'modelo', 'llm_model'),
                fld('Familia', 'familia', 'llm_familia'),
                fld('Tier', 'tier', 'llm_tier')
            ],
            y_fields=[
                fld('Chamadas', 'chamadas', 'llm_model'),
                fld('TTFT (ms)', 'ttft_medio_ms', 'llm_ttft_ms'),
                fld('Total (ms)', 'total_medio_ms', 'llm_total_ms'),
                fld('Load (ms)', 'load_medio_ms', 'llm_load_ms'),
                fld('Tokens In', 'tokens_in', 'llm_input_tokens'),
                fld('Tokens Out', 'tokens_out', 'llm_output_tokens'),
                fld('tok/s', 'tok_s_medio', 'llm_tok_per_sec'),
                fld('Custo USD', 'custo_usd', 'llm_custo_estimado_usd')
            ],
            unit='default', decimals=2.0, dynamic_cols=True
        ),
        sql_panel(
            'llm_bar_ttft', 2, 'bar',
            'TTFT Medio por Modelo (ms)',
            'Time to First Token: quanto menor, mais responsiva a experiencia.',
            \"SELECT llm_model AS modelo, ROUND(AVG(llm_ttft_ms), 0) AS ttft_ms FROM llm_observability WHERE llm_event = 'llm_generate' GROUP BY llm_model ORDER BY ttft_ms ASC\",
            'llm_observability', 0, 9, 16, 9,
            x_fields=[fld('Modelo', 'modelo', 'llm_model')],
            y_fields=[fld('TTFT (ms)', 'ttft_ms', 'llm_ttft_ms')],
            unit='milliseconds', decimals=0.0
        ),
        sql_panel(
            'llm_bar_total', 3, 'bar',
            'Tempo Total Medio por Modelo (ms)',
            'Latencia ponta a ponta de geracao da resposta.',
            \"SELECT llm_model AS modelo, ROUND(AVG(llm_total_ms), 0) AS total_ms FROM llm_observability WHERE llm_event = 'llm_generate' GROUP BY llm_model ORDER BY total_ms ASC\",
            'llm_observability', 16, 9, 16, 9,
            x_fields=[fld('Modelo', 'modelo', 'llm_model')],
            y_fields=[fld('Tempo total (ms)', 'total_ms', 'llm_total_ms')],
            unit='milliseconds', decimals=0.0
        ),
        sql_panel(
            'llm_bar_tps', 4, 'bar',
            'Velocidade Media (tokens/s)',
            'Throughput medio de geracao em CPU.',
            \"SELECT llm_model AS modelo, ROUND(AVG(llm_tok_per_sec), 2) AS tok_per_sec FROM llm_observability WHERE llm_event = 'llm_generate' GROUP BY llm_model ORDER BY tok_per_sec DESC\",
            'llm_observability', 32, 9, 16, 9,
            x_fields=[fld('Modelo', 'modelo', 'llm_model')],
            y_fields=[fld('tokens/s', 'tok_per_sec', 'llm_tok_per_sec')],
            unit='default', decimals=2.0
        ),
        sql_panel(
            'llm_bar_warmup', 5, 'bar',
            'Cold Start / Aquecimento Medio (ms)',
            'Tempo gasto em POST /ollama/warmup para carregar os pesos em RAM.',
            \"SELECT llm_model AS modelo, ROUND(AVG(llm_total_ms), 0) AS warmup_ms FROM llm_observability WHERE llm_event = 'llm_warmup' GROUP BY llm_model ORDER BY warmup_ms ASC\",
            'llm_observability', 0, 18, 24, 9,
            x_fields=[fld('Modelo', 'modelo', 'llm_model')],
            y_fields=[fld('Warmup (ms)', 'warmup_ms', 'llm_total_ms')],
            unit='milliseconds', decimals=0.0
        ),
        sql_panel(
            'llm_pie_cost', 6, 'pie',
            'FinOps for AI - Custo Simulado por Modelo (USD)',
            'Custo equivalente em nuvem baseado na tabela catalogo_custos_llm.',
            \"SELECT llm_model AS modelo, ROUND(SUM(llm_custo_estimado_usd), 6) AS custo_usd FROM llm_observability WHERE llm_event = 'llm_generate' GROUP BY llm_model\",
            'llm_observability', 24, 18, 24, 9,
            x_fields=[fld('Modelo', 'modelo', 'llm_model')],
            y_fields=[fld('Custo (USD)', 'custo_usd', 'llm_custo_estimado_usd')],
            unit='default', decimals=6.0
        )
    ]
}

tab_infra = {
    'tabId': 'infra_antes_depois',
    'name': 'Impacto na Infra (Antes x Depois)',
    'panels': [
        promql_panel(
            'infra_cpu_container', 1, 'line',
            'CPU por Container (main vs. ollama)',
            'Compare o consumo de CPU antes e depois da subida e inferencia do container ollama.',
            'container_cpu_utilization{}',
            'container_cpu_utilization', '{container_name}',
            0, 0, 24, 10, unit='percent', decimals=1.0
        ),
        promql_panel(
            'infra_mem_container', 2, 'line',
            'Memoria por Container (Bytes)',
            'Evidencia o salto de RAM ao carregar modelos maiores (ex.: deepseek-r1:7b).',
            'container_memory_usage_total{}',
            'container_memory_usage_total', '{container_name}',
            24, 0, 24, 10, unit='bytes', decimals=1.0
        ),
        sql_panel(
            'infra_syn_latency', 3, 'bar',
            'Latencia Media dos Checks Sinteticos (ms)',
            'Verifica se a saturacao de CPU da LLM afetou a API/Frontend.',
            \"SELECT synthetics_name AS check_name, ROUND(AVG(response_time_ms), 2) AS avg_ms FROM synthetics_reais GROUP BY synthetics_name ORDER BY avg_ms DESC\",
            'synthetics_reais', 0, 10, 24, 9,
            x_fields=[fld('Check', 'check_name', 'synthetics_name')],
            y_fields=[fld('Latencia (ms)', 'avg_ms', 'response_time_ms')],
            unit='milliseconds', decimals=1.0
        ),
        sql_panel(
            'infra_logs_origem', 4, 'bar',
            'Logs Enriquecidos por Origem e Severidade',
            'Resultado do pipeline aiops_higiene_e_enriquecimento_logs (ja sem ruido kernel audit).',
            \"SELECT origem, severity, COUNT(*) AS total FROM logs_enriquecidos GROUP BY origem, severity ORDER BY total DESC\",
            'logs_enriquecidos', 24, 10, 24, 9,
            x_fields=[fld('Origem', 'origem', 'origem')],
            y_fields=[fld('Total', 'total', 'origem')],
            breakdown_fields=[fld('Severidade', 'severity', 'severity')],
            unit='default', decimals=0.0
        )
    ]
}

tab_gov = {
    'tabId': 'governanca_lgpd',
    'name': 'Governanca & LGPD',
    'panels': [
        sql_panel(
            'gov_tbl_lgpd', 1, 'table',
            'Conformidade LGPD & Qualidade (Agregado por Modelo)',
            'Valores agregados de traces (sem exibir prompts/respostas brutos). Valida impacto de OLLAMA_CAPTURE_CONTENT.',
            \"SELECT gen_ai_request_model AS modelo, COUNT(*) AS requisicoes, SUM(CASE WHEN gen_ai_input_messages IS NOT NULL AND gen_ai_input_messages <> '' THEN 1 ELSE 0 END) AS com_conteudo, SUM(CASE WHEN gen_ai_input_messages IS NULL OR gen_ai_input_messages = '' THEN 1 ELSE 0 END) AS sem_conteudo_lgpd, SUM(CASE WHEN gen_ai_response_finish_reasons LIKE '%length%' THEN 1 ELSE 0 END) AS truncadas, ROUND(AVG(CAST(llm_response_chars AS DOUBLE)), 0) AS avg_resp_chars, SUM(CASE WHEN CAST(llm_has_thinking AS STRING) = 'true' THEN 1 ELSE 0 END) AS com_thinking FROM default WHERE operation_name = 'llm.generate' GROUP BY gen_ai_request_model ORDER BY requisicoes DESC\",
            'default', 0, 0, 48, 9,
            x_fields=[fld('Modelo', 'modelo', 'gen_ai_request_model')],
            y_fields=[
                fld('Requisicoes', 'requisicoes', 'gen_ai_request_model'),
                fld('Com conteudo', 'com_conteudo', 'gen_ai_input_messages'),
                fld('Sem PII (LGPD)', 'sem_conteudo_lgpd', 'gen_ai_input_messages'),
                fld('Truncadas', 'truncadas', 'gen_ai_response_finish_reasons'),
                fld('Media chars', 'avg_resp_chars', 'llm_response_chars'),
                fld('Com thinking', 'com_thinking', 'llm_has_thinking')
            ],
            unit='default', decimals=0.0, stream_type='traces', dynamic_cols=True
        ),
        sql_panel(
            'gov_bar_breakdown', 2, 'bar',
            'Anatomia da Latencia (Load vs. Prefill vs. Total ms)',
            'Mostra quanto do tempo foi cold start (RAM), prefill (leitura do prompt) e geracao total.',
            \"SELECT gen_ai_request_model AS modelo, ROUND(AVG(CAST(llm_load_duration_ms AS DOUBLE)), 0) AS load_ms, ROUND(AVG(CAST(llm_prompt_eval_duration_ms AS DOUBLE)), 0) AS prefill_ms, ROUND(AVG(CAST(llm_total_duration_ms AS DOUBLE)), 0) AS total_ms FROM default WHERE operation_name = 'llm.generate' GROUP BY gen_ai_request_model ORDER BY total_ms ASC\",
            'default', 0, 9, 24, 9,
            x_fields=[fld('Modelo', 'modelo', 'gen_ai_request_model')],
            y_fields=[
                fld('Load (ms)', 'load_ms', 'llm_load_duration_ms'),
                fld('Prefill (ms)', 'prefill_ms', 'llm_prompt_eval_duration_ms'),
                fld('Total (ms)', 'total_ms', 'llm_total_duration_ms')
            ],
            unit='milliseconds', decimals=0.0, stream_type='traces'
        ),
        sql_panel(
            'gov_bar_finish', 3, 'bar',
            'Motivo de Termino (finish_reason)',
            'Detecta respostas cortadas por max_tokens (length) vs. conclusao normal (stop).',
            \"SELECT gen_ai_request_model AS modelo, COALESCE(gen_ai_response_finish_reasons, 'legacy') AS finish_reason, COUNT(*) AS total FROM default WHERE operation_name = 'llm.generate' GROUP BY gen_ai_request_model, gen_ai_response_finish_reasons ORDER BY total DESC\",
            'default', 24, 9, 24, 9,
            x_fields=[fld('Modelo', 'modelo', 'gen_ai_request_model')],
            y_fields=[fld('Total', 'total', 'gen_ai_request_model')],
            breakdown_fields=[fld('Finish Reason', 'finish_reason', 'gen_ai_response_finish_reasons')],
            unit='default', decimals=0.0, stream_type='traces'
        ),
        sql_panel(
            'gov_tbl_users', 4, 'table',
            'Consumo Agregado por Usuario (Sem Conteudo)',
            'Governanca e FinOps por usuario/sessao sem expor mensagens individuais.',
            \"SELECT COALESCE(user_id, 'anonimo') AS usuario, COUNT(DISTINCT gen_ai_conversation_id) AS sessoes, COUNT(*) AS interacoes, SUM(gen_ai_usage_total_tokens) AS tokens_totais, ROUND(SUM(gen_ai_usage_cost), 6) AS custo_usd FROM default WHERE operation_name = 'llm.generate' GROUP BY user_id ORDER BY interacoes DESC\",
            'default', 0, 18, 24, 9,
            x_fields=[fld('Usuario', 'usuario', 'user_id')],
            y_fields=[
                fld('Sessoes', 'sessoes', 'gen_ai_conversation_id'),
                fld('Interacoes', 'interacoes', 'user_id'),
                fld('Tokens', 'tokens_totais', 'gen_ai_usage_total_tokens'),
                fld('Custo USD', 'custo_usd', 'gen_ai_usage_cost')
            ],
            unit='default', decimals=2.0, stream_type='traces', dynamic_cols=True
        ),
        sql_panel(
            'gov_tbl_length', 5, 'table',
            'Prompt Engineering: Resposta Curta vs. Media',
            'Compara impacto de tamanho do prompt em tokens de saida, caracteres, TTFT e custo.',
            \"SELECT COALESCE(llm_response_length, 'padrao') AS modo_resposta, COUNT(*) AS chamadas, ROUND(AVG(CAST(gen_ai_usage_output_tokens AS DOUBLE)), 1) AS avg_tokens_out, ROUND(AVG(CAST(llm_response_chars AS DOUBLE)), 0) AS avg_chars, ROUND(AVG(CAST(llm_ttft_ms AS DOUBLE)), 0) AS avg_ttft_ms, ROUND(SUM(gen_ai_usage_cost), 6) AS custo_usd FROM default WHERE operation_name = 'llm.generate' GROUP BY llm_response_length ORDER BY chamadas DESC\",
            'default', 24, 18, 24, 9,
            x_fields=[fld('Modo', 'modo_resposta', 'llm_response_length')],
            y_fields=[
                fld('Chamadas', 'chamadas', 'llm_response_length'),
                fld('Tokens Out', 'avg_tokens_out', 'gen_ai_usage_output_tokens'),
                fld('Media chars', 'avg_chars', 'llm_response_chars'),
                fld('TTFT (ms)', 'avg_ttft_ms', 'llm_ttft_ms'),
                fld('Custo USD', 'custo_usd', 'gen_ai_usage_cost')
            ],
            unit='default', decimals=2.0, stream_type='traces', dynamic_cols=True
        ),
        sql_panel(
            'gov_bar_guardrails', 6, 'bar',
            'Guardrails por Acao (Seguranca & PII)',
            'Eventos permitidos (allow), PII mascarado (redact_pii) e bloqueios (block_injection).',
            \"SELECT COALESCE(llm_guardrail_action, 'allow') AS acao, COUNT(*) AS total FROM llm_observability WHERE llm_event IN ('llm_generate', 'llm_guardrail') GROUP BY llm_guardrail_action ORDER BY total DESC\",
            'llm_observability', 0, 27, 24, 9,
            x_fields=[fld('Acao', 'acao', 'llm_guardrail_action')],
            y_fields=[fld('Total', 'total', 'llm_guardrail_action')],
            unit='default', decimals=0.0, stream_type='logs'
        ),
        sql_panel(
            'gov_bar_feedback', 7, 'bar',
            'Feedback de Qualidade (Positivo vs. Negativo)',
            'Avaliacoes explicitas dos usuarios (thumbs up = 1, thumbs down = -1) por modelo.',
            \"SELECT llm_model AS modelo, CASE WHEN llm_feedback_score > 0 THEN 'positivo' ELSE 'negativo' END AS avaliacao, COUNT(*) AS total FROM llm_observability WHERE llm_event = 'llm_feedback' GROUP BY llm_model, avaliacao ORDER BY total DESC\",
            'llm_observability', 24, 27, 24, 9,
            x_fields=[fld('Modelo', 'modelo', 'llm_model')],
            y_fields=[fld('Total', 'total', 'llm_feedback_score')],
            breakdown_fields=[fld('Avaliacao', 'avaliacao', 'llm_feedback_score')],
            unit='default', decimals=0.0, stream_type='logs'
        ),
        sql_panel(
            'gov_tbl_changes', 8, 'table',
            'Auditoria de Mudancas (Modal de Governanca & Deploy)',
            'Rastreia alteracoes de toggles (LGPD, Guardrails, Feedback e versao de prompt) feitas em runtime.',
            \"SELECT _timestamp, llm_changed_by AS autor, llm_prompt_version AS prompt, llm_guardrails_enabled AS guardrails, llm_capture_content AS lgpd_conteudo, llm_config_diff AS diff, llm_guardrail_reason AS motivo FROM llm_observability WHERE llm_event = 'llm_config_change' ORDER BY _timestamp DESC LIMIT 20\",
            'llm_observability', 0, 36, 48, 8,
            x_fields=[
                fld('Autor', 'autor', 'llm_changed_by'),
                fld('Prompt', 'prompt', 'llm_prompt_version'),
                fld('Guardrails', 'guardrails', 'llm_guardrails_enabled'),
                fld('LGPD', 'lgpd_conteudo', 'llm_capture_content'),
                fld('Diff', 'diff', 'llm_config_diff'),
                fld('Motivo', 'motivo', 'llm_guardrail_reason')
            ],
            y_fields=[],
            unit='default', decimals=0.0, stream_type='logs', dynamic_cols=True
        )
    ]
}

dashboard = {
    'version': 5,
    'title': title,
    'description': desc,
    'role': '',
    'owner': '',
    'created': datetime.datetime.now(datetime.timezone.utc).isoformat().replace('+00:00', 'Z'),
    'tabs': [tab_llm, tab_infra, tab_gov],
    'variables': {'list': [], 'showDynamicFilters': False},
    'defaultDatetimeDuration': {'type': 'relative', 'relativeTimePeriod': '1h'}
}
print(json.dumps(dashboard))
" "$DASHBOARD_TITLE" "$DASHBOARD_DESC")"

    if [[ -n "$existing_id" ]]; then
        local existing_hash
        existing_hash="$(o2_api GET "/api/${OPENOBSERVE_ORG}/dashboards/${existing_id}" \
            | python3 -c "import sys,json; print(json.load(sys.stdin).get('hash',''))")"
        o2_api PUT "/api/${OPENOBSERVE_ORG}/dashboards/${existing_id}?hash=${existing_hash}" -d "$payload" >/dev/null
        ok "Dashboard atualizado: ${DASHBOARD_TITLE} [id=${existing_id}]"
    else
        local created_id
        created_id="$(o2_api POST "/api/${OPENOBSERVE_ORG}/dashboards" -d "$payload" \
            | python3 -c "import sys,json; d=json.load(sys.stdin); print((d.get('v5') or d).get('dashboardId',''))")"
        ok "Dashboard criado: ${DASHBOARD_TITLE} [id=${created_id:-ok}]"
    fi
}

show_status() {
    echo "=========================================="
    echo "       DASHBOARDS - OPENOBSERVE"
    echo "=========================================="
    o2_api GET "/api/${OPENOBSERVE_ORG}/dashboards" | python3 -c "
import sys, json
items = json.load(sys.stdin).get('dashboards', [])
print(f'Total de dashboards: {len(items)}')
for d in items:
    v5 = d.get('v5') or d
    tabs = len(v5.get('tabs', []))
    panels = sum(len(t.get('panels', [])) for t in v5.get('tabs', []))
    print(f\"  - {v5.get('title')} | tabs={tabs} | panels={panels} | id={v5.get('dashboardId')}\")
"
    echo "=========================================="
}

clean_dashboard() {
    local did
    did="$(find_dashboard_id)"
    if [[ -n "$did" ]]; then
        o2_api DELETE "/api/${OPENOBSERVE_ORG}/dashboards/${did}" >/dev/null
        ok "Dashboard removido: ${DASHBOARD_TITLE} (${did})"
    else
        info "Dashboard '${DASHBOARD_TITLE}' nao encontrado."
    fi
}

# ==========================================
# MAIN
# ==========================================

MODE="${1:-apply}"
check_deps

case "$MODE" in
    apply)
        apply_dashboard
        show_status
        ;;
    --status)
        show_status
        ;;
    --clean)
        clean_dashboard
        ;;
    -h|--help)
        sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
        ;;
    *)
        error "Opcao desconhecida: ${MODE}"
        echo "Use: ./dashboard_run.sh [--status | --clean | --help]"
        exit 1
        ;;
esac
