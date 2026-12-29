# OpenObserve (O2) – FIAP Observabilidade para QUANTUM

Laboratório de observabilidade self-hosted baseado em Ubuntu, Docker e OpenObserve OSS.

O objetivo é construir um ambiente prático para monitoramento de infraestrutura, aplicações distribuídas, experiência do usuário e aplicações com Inteligência Artificial Generativa (LLMs).

## 1. Arquitetura do laboratório

O OpenObserve será o backend central de observabilidade, recebendo métricas, logs e traces dos demais componentes.

| Componente | Tecnologia | Sinais |
|---|---|---|
| Observability Backend | OpenObserve OSS (v1.3.0) | Metrics, Logs, Traces, RUM, Synthetics, Pipelines, Profiles |
| Infrastructure | Ubuntu Linux | Metrics, Logs (`Infra > Hosts`) |
| Containers | Docker | Metrics, Logs |
| Application Backend | Java + Quarkus (JVM / Java 21) | Traces, Metrics, Logs |
| Real User Monitoring | HTML + JavaScript | RUM, Errors, Performance |
| Synthetic Monitoring | `sonda_sintetica.sh` + O2 Synthetics | HTTP/API, TCP, Latência, `POST /apichat` |
| Data Pipelines (AIOps) | `pipeline_run.sh` + VRL (Real-time) | Redução de ruído, Enriquecimento, FinOps |
| Continuous Profiling *(pós-Ollama)* | `async-profiler 4.5+` + OTLP Profiles | CPU (`ctimer`), Wall-clock (`wall`), Alloc |
| LLM *(branch `ollama`)* | Ollama (`gemma2:2b`, `phi4-mini`, `deepseek-r1:7b`) | Metrics, Logs, Traces (`llm.warmup`, `llm.generate`) |
| Telemetry | OpenTelemetry Collector (`otelcol-contrib`) | Metrics, Logs, Traces |

## 2. OpenObserve OSS

### Requisitos

- Ubuntu Linux 22.04 ou superior.
- Docker Engine.
- Docker Compose (opcional).
- curl.

### Instalação do Docker

Caso ainda não esteja instalado:

```bash
curl -fsSL https://get.docker.com | sudo sh
```

### Inicialização

Subir ambos os serviços (`openobserve` e `chat`) juntos usando o `docker-compose.yml` unificado na raiz:

```bash
docker compose up -d --build
```

Ou subir cada serviço separadamente (na mesma rede interna do Compose):

```bash
chmod +x openobserve_run.sh remove_openobserve.sh chat_run.sh

# Somente o OpenObserve
./openobserve_run.sh

# Somente o Quantum Chat (Quarkus)
./chat_run.sh
```

O script `openobserve_run.sh` realiza:

- Verificação das dependências (`docker`, `docker compose`, `curl`).
- Identificação do IP público via `checkip.amazonaws.com`.
- Criação do diretório local de dados (`./data`).
- Subida do serviço `openobserve` via `docker-compose.yml`.
- Verificação da inicialização (`/healthz`).
- Exibição dos endereços de acesso.

### Acesso

| Parâmetro | Valor |
|---|---|
| URL (OpenObserve) | http://IP_PUBLICO:5080 |
| Usuário | quantum@fiap.com.br |
| Senha | Fiap@123 |
| HTTP / API / OTLP | 5080 |
| OTLP gRPC | 5081 |
| Persistência | ./data |
| URL (Quantum Chat) | http://IP_PUBLICO:8080 |
| API REST (Chat) | http://IP_PUBLICO:8080/apichat |
| Swagger UI (Chat) | http://IP_PUBLICO:8080/q/swagger-ui |
| WebSocket (Chat) | ws://IP_PUBLICO:8080/chat/{username} |

**Importante:** a senha é didática e inadequada para ambientes expostos. A versão utilizada pode exigir uma senha mais forte. Utilize regras restritivas no Security Group e não exponha a interface administrativa publicamente.

### Remoção

Remover o container do OpenObserve e os dados persistentes (`./data`), preservando a imagem Docker:

```bash
./remove_openobserve.sh
```

Remover container, dados (`./data`) e também a imagem Docker (com confirmação `DELETE`):

```bash
./remove_openobserve.sh --purge
```

Parar e remover todos os serviços do `docker-compose.yml` (sem apagar `./data`):

```bash
docker compose down
```

## 3. Estrutura do repositório

```text
quantum-chat/
│
├── README.md
├── .gitignore                    # Ignora data/, ollama-data/, target/, .env, artefatos de profiling
├── docker-compose.yml            # Orquestra openobserve + otel-collector + chat + ollama
├── otel-collector-config.yaml    # Pipelines OTel (otlp, hostmetrics, docker_stats, filelog)
│
├── openobserve_run.sh
├── remove_openobserve.sh
│
├── chat_run.sh
├── chat/                         # Aplicação Java + Quarkus (REST + WebSocket + index.html)
│
├── ollama_run.sh                 # Sobe stack + ollama, baixa 3 modelos e rebuilda o chat
├── dashboard_run.sh              # Provisiona o dashboard comparativo (3 abas, 15 painéis)
│
├── sonda_sintetica.sh            # Checks nativos Synthetics (HTTP/TCP) + POST /apichat didático
├── pipeline_run.sh               # Pipelines VRL de AIOps (redução de ruído e enriquecimento)
│
├── netdata_run.sh
├── remove_netdata.sh
├── monitor.sh
│
├── data/                         # Dados persistentes do OpenObserve (ignorada no Git)
└── ollama-data/                  # Pesos dos modelos Ollama (ignorada no Git)
```

O `docker-compose.yml` na raiz centraliza `openobserve`, `otel-collector`, `chat` e `ollama` na mesma rede interna (`http://openobserve:5080` e `http://ollama:11434`), mantendo a possibilidade de subir ou parar cada serviço de forma independente.

## 4. Componentes do laboratório

### 4.1 Ubuntu Infrastructure Monitoring

Objetivo: monitorar o sistema operacional e seus recursos.

Indicadores:

- CPU utilization.
- Memory utilization.
- Disk utilization.
- Filesystem.
- Network traffic.
- System load.
- Process monitoring.
- Docker container metrics.
- System logs.
- Journald.

Tecnologia implementada: OpenTelemetry Collector (`otelcol-contrib`) configurado em `otel-collector-config.yaml`, com receivers `hostmetrics`, `docker_stats`, `prometheus`, `filelog/ubuntu` e `filelog/docker`.

**Correção aplicada para a tela `Infra > Hosts`:**
- Pipeline dedicado `metrics/host` com os processors `resourcedetection/system` (`host.name` e `os.type`) e `resource/host` (sobrescrevendo `host.name` com o hostname real da VM, ex.: `fiaplab-1-aluno`, sem afetar o `host_name` das métricas OTLP do Quarkus).
- Métrica `system.memory.utilization` habilitada no scraper `memory`.

### 4.2 Quarkus Chat Application

Objetivo: demonstrar observabilidade de aplicações Java e comunicação em tempo real.

Tecnologias:

- Java.
- Quarkus.
- REST API.
- WebSocket.
- OpenTelemetry Java Agent.

Indicadores:

- HTTP request rate.
- Response time.
- Error rate.
- JVM heap.
- Garbage Collection.
- Thread count.
- WebSocket connections.
- Messages sent/received.
- Application traces.
- Distributed tracing.

A aplicação deverá demonstrar a comunicação entre browser, backend Quarkus e Ollama.

### 4.3 Real User Monitoring (RUM)

Objetivo: monitorar a experiência real do usuário no navegador.

Tecnologias:

- HTML5.
- CSS.
- JavaScript.
- OpenObserve Browser RUM SDK.

Indicadores:

- Page load time.
- Largest Contentful Paint (LCP).
- First Input Delay / Interaction to Next Paint.
- Cumulative Layout Shift (CLS).
- JavaScript errors.
- User interactions.
- HTTP resources.
- Browser performance.

### 4.4 Ollama – LLM Observability *(branch `ollama`)*

Objetivo: demonstrar monitoramento e comparação de **3 modelos de famílias e tamanhos distintos** executados localmente via Docker (`http://ollama:11434`), separando **cold start** (aquecimento) de **inferência quente** (streaming).

**Execução em 1 comando a partir da branch `main`:**

```bash
git checkout ollama
chmod +x ollama_run.sh
./ollama_run.sh
```

O script `ollama_run.sh` garante `openobserve` e `otel-collector` ativos, sobe o container `ollama`, baixa os 3 modelos (~8.8 GB total), recompila o Quarkus e reinicia o `quantum-chat` com token de RUM.

| Tier | Modelo | Família | Params | Disco (`q4`) | Papel no comparativo |
|---|---|---|---|---|---|
| **1 — Leve** | `gemma2:2b` | Google | ~2.6B | ~1.6 GB | Baseline rápido (TTFT baixo e menor consumo) |
| **2 — Médio** | `phi4-mini` | Microsoft | ~3.8B | ~2.5 GB | Equilíbrio qualidade/latência |
| **3 — Pesado (Reasoning)** | `deepseek-r1:7b` | DeepSeek | ~7B | ~4.7 GB | *Chain-of-thought* (`thinking`), evidencia salto de tokens, TTFT, CPU e RAM |

Configurações no `docker-compose.yml`:
- `OLLAMA_MAX_LOADED_MODELS=1` e `OLLAMA_KEEP_ALIVE=5m` (mantém 1 modelo em RAM por vez, evitando OOM em 15 GiB RAM).
- `OLLAMA_BASE_URL=http://ollama:11434`, `OLLAMA_MODEL=gemma2:2b`, `OLLAMA_TIMEOUT_SECS=180`.
- `data/` e `ollama-data/` estão ignoradas no `.gitignore`.

- **Endpoints e telemetria no Quarkus (`OllamaResource.java` + `StartWebSocket.java` + `ProfilingResource.java`):**
  - `GET /ollama/models`: lista modelos instalados com rótulos `Leve`, `Médio` e `Pesado` no seletor do frontend.
  - `POST /ollama/warmup`: aquece o modelo selecionado (`keep_alive: 5m`, 0 tokens) automaticamente ao trocar de modelo, separando **cold start** (`llm.warmup`) de **inferência quente** (`llm.generate`).
  - Seletor de tamanho de resposta (`curta` / `media`) com *prompt engineering* via campo `system` + `options.num_predict`.
  - **Observabilidade de IA completa** no span `llm.generate`: `gen_ai.operation.name="chat"`, `gen_ai.provider.name="ollama"`, `gen_ai.conversation.id`, `user.id`, `gen_ai.request/response.model`, `gen_ai.usage.*_tokens`, `gen_ai.usage.cost`, `gen_ai.response.finish_reasons`, `llm.prompt_eval_duration_ms`, `llm.load_duration_ms`, `llm.ttft_ms`, `llm.has_thinking`, e conversa (`gen_ai.input.messages` / `gen_ai.output.messages`) controlada por `OLLAMA_CAPTURE_CONTENT=true|false` (LGPD).
  - **Profiling somente no backend** (`async-profiler 4.6` em `Dockerfile.jvm`): `POST /profiling/capture`, `GET /profiling/status`, `GET /profiling/flamegraph/{id}` (com patch `link_table[0]` para ingestão OTLP no OpenObserve `v1.3.0`).
- **Dashboard comparativo (`dashboard_run.sh`):** cria/atualiza **"AIOps Lab - Comparativo Baseline vs. Ollama"** com 3 abas (`Comparativo LLM & FinOps`, `Impacto na Infra (Antes x Depois)` e `Governanca & LGPD` — valores agregados sem texto bruto).

Comandos:

```bash
./ollama_run.sh                  # Fluxo completo (stack + ollama + pull + rebuild chat)
./ollama_run.sh --no-pull        # Sobe stack/ollama e rebuilda chat sem baixar modelos
./ollama_run.sh --no-chat        # Apenas sobe ollama e baixa os 3 modelos
./ollama_run.sh --status         # Lista modelos instalados e espaço em ollama-data/
./ollama_run.sh --test gemma2:2b # Faz 1 prompt curto de teste direto na API do Ollama
```

O laboratório permite comparar modelos e observar o impacto do tamanho e da arquitetura (*chat* vs. *reasoning*) no consumo de CPU e RAM coletado automaticamente pelo `otel-collector` (`docker_stats`).

### 4.5 Monitoramento Sintético (Synthetics)

Objetivo: validar proativamente a disponibilidade e a latência do ambiente antes que um usuário real seja impactado, além de alimentar traces, métricas e logs reais no Quarkus.

Implementação: `sonda_sintetica.sh`

Checks configurados na tela nativa de **Synthetics** (location pública `lab-local`, pool `net-lab-local`):

- **HTTP / API:** `GET http://chat:8080/apichat`
- **HTTP / API:** `GET http://chat:8080/`
- **HTTP / API:** `GET http://chat:8080/rum-config.json`
- **Porta TCP:** `chat:8080`
- **Porta TCP:** `openobserve:5080`

Ao final de cada ciclo, o script envia **1 chamada `POST /apichat`** com uma mensagem em linguagem natural e didática sobre **Observabilidade e AIOps**, resumindo o resultado do ciclo (`status`, testes aprovados/falhos, latência média e individual).

Comandos:

```bash
chmod +x sonda_sintetica.sh
./sonda_sintetica.sh              # Garante location/checks e executa 1 ciclo
./sonda_sintetica.sh --status     # Lista checks, status, latência e locations
./sonda_sintetica.sh --loop 60    # Executa continuamente a cada 60s
./sonda_sintetica.sh --clean      # Remove os checks e a location lab-local
```

**Comportamento no OpenObserve v1.3.0 OSS:** a listagem nativa de Synthetics lê `synthetics_results` diretamente e exibe `status` (`passed`/`failed`), `last_check_at` e `last_response_ms` reais. Apenas as entradas da sub-aba `/runs` permanecem como `pending`, pois o ciclo completo de `jobs/lease` exige AWS Lambda ou Enterprise.

### 4.6 Pipelines de Dados & VRL (AIOps)

Objetivo: demonstrar transformação, higiene de dados, redução de ruído e enriquecimento semântico em tempo real usando VRL (*Vector Remap Language*).

> **O que é VRL (Vector Remap Language)?**
> É uma linguagem de transformação de dados open source (criada pelo projeto Vector/Datadog e adotada pelo OpenObserve), escrita em Rust, segura, rápida e voltada especificamente para manipular eventos de observabilidade (logs, métricas e traces) **antes ou durante a ingestão**.
> Com poucos comandos em VRL é possível **filtrar/descartar** ruído (`abort`), **criar ou normalizar campos** (ex.: `origem`, `severity`), **extrair JSON/regex** e **mascarar dados sensíveis** (ex.: anonimizar IP para LGPD).

Implementação: `pipeline_run.sh` (idempotente, com `after_flatten: true` para tratar campos OTLP como `log.file.name` → `log_file_name`).

Pipelines ativos:

| Conceito AIOps | Nome do Pipeline | Função VRL | Fluxo | O que faz |
|---|---|---|---|---|
| **Redução de Ruído** *(Noise Reduction)* | `aiops_reducao_ruido_sintetico` | `fn_descarta_ruido_sintetico` | `synthetics_results` → `synthetics_reais` | Descarta erros falsos de `error_source="dispatch"`, enriquece com `catalogo_checks_sla` (calculando `sla_violado`) e preserva apenas medições reais |
| **Higiene & Enriquecimento** *(FinOps + Context)* | `aiops_higiene_e_enriquecimento_logs` | `fn_enriquece_e_filtra_logs` | `default` → `logs_enriquecidos` | Descarta ruído repetitivo `kernel: audit: type=1400`, classifica `origem`, enriquece com `catalogo_servicos_aiops` (CMDB/runbook) e normaliza `severity` (`INFO`, `WARN`, `ERROR`) |

Tabelas de Enriquecimento (*Enrichment Tables*) gerenciadas pelo mesmo script (funcionam como um mini-CMDB/catálogo CSV consultado em tempo real via `get_enrichment_table_record` no VRL):

| Tabela | Chave | Pipeline vinculado | Contexto anexado |
|---|---|---|---|
| `catalogo_servicos_aiops` | `origem` | `aiops_higiene_e_enriquecimento_logs` | `servico_negocio`, `time_responsavel`, `criticidade`, `sla_alvo_pct`, `centro_custo`, `runbook` |
| `catalogo_checks_sla` | `synthetics_name` | `aiops_reducao_ruido_sintetico` | `jornada`, `criticidade`, `equipe_oncall`, `limite_latencia_ms` e cálculo booleano `sla_violado` |
| `catalogo_custos_llm` *(pós-Ollama)* | `model_name` | `aiops_telemetria_llm_observabilidade` | Custos equivalentes por 1K tokens e perfil do modelo para **FinOps for AI** |

Os streams originais (`synthetics_results` e `default`) permanecem intactos para permitir comparar **antes vs. depois** em aula.

Próximos pipelines planejados:

- **`aiops_mascaramento_lgpd_e_ux`** (`_rumdata` → `rum_qualidade`): anonimização de IPv4 (LGPD) e flag `ux_alerta` (frustração, erro JS ou INP > 200 ms).
- **`aiops_telemetria_llm_observabilidade`** *(pós-Ollama)*: extração de modelo, latência, tokens e erros em um stream dedicado `llm_observabilidade`.

Comandos:

```bash
chmod +x pipeline_run.sh
./pipeline_run.sh            # Cria ou atualiza tabelas, funções VRL e pipelines
./pipeline_run.sh --status   # Lista pipelines, funções VRL e tabelas de enriquecimento
./pipeline_run.sh --clean    # Remove os pipelines, funções e tabelas criados pelo script
```

### 4.7 Continuous Profiling *(planejado após o Ollama)*

Objetivo: identificar quais funções do backend Quarkus consomem CPU ou ficam bloqueadas em I/O durante o processamento — incluindo chamadas futuras ao Ollama local.

Avaliação validada no ambiente atual:

- **Stack:** Quarkus `4.0.2.1` + Java `21` em modo JVM (`Dockerfile.jvm`) + `async-profiler 4.5+` (versões anteriores emitem schema OTLP antigo incompatível).
- **Backend OpenObserve:** ingestão OTLP Profiles já ativa em `v1.3.0` OSS (`POST /api/default/v1development/profiles` → `200 OK`; `otelcol-contrib 0.167.0` compatível).
- **Restrição de kernel:** o host possui `kernel.perf_event_paranoid = 4` e o container roda sem privilégios (`USER 185`). Por isso, deve-se usar **`-e ctimer`** (ou `-e itimer`) para CPU real sem root, e **`-e wall`** para enxergar esperas de I/O (essencial nas chamadas ao Ollama).
- **Saídas planejadas:** Flamegraph HTML interativo embutido/aberto pelo frontend HTML+JS (`index.html`) + exportação `-o otlp --total` para o OpenObserve.
- **Dimensionamento para Ollama (2 vCPUs, 15 GiB RAM, sem GPU):** priorizar modelos pequenos/quantizados (`llama3.2:1b`, `qwen2.5:1.5b`) configurados via `OLLAMA_BASE_URL` e `extra_hosts` no `docker-compose.yml`, evitando bloquear o event loop do Vert.x.

---

## 5. Prompt mestre para criação dos componentes

Utilize o prompt abaixo para solicitar a implementação de cada novo componente do laboratório.

Ele foi elaborado para manter consistência entre os scripts, evitar dependências desnecessárias e garantir integração com o OpenObserve já instalado.

### Prompt reutilizável

Você é um engenheiro especialista em Linux, Docker, DevOps, OpenTelemetry e Observabilidade.

Estou desenvolvendo um laboratório educacional de observabilidade baseado em Ubuntu Linux e OpenObserve OSS self-hosted.

Preciso implementar o seguinte componente:

**COMPONENTE:** [INFORMAR COMPONENTE]

**OBJETIVO:** [INFORMAR OBJETIVO DO COMPONENTE]

**TECNOLOGIAS:** [INFORMAR TECNOLOGIAS]

**REQUISITOS ESPECÍFICOS:** [INFORMAR REQUISITOS]

### 1. Ambiente existente

O laboratório já possui OpenObserve OSS instalado e funcionando.

Configurações:

- Sistema operacional: Ubuntu.
- Container: openobserve.
- Imagem: public.ecr.aws/zinclabs/openobserve:latest.
- Porta HTTP/API: 5080.
- Porta OTLP HTTP: 5080.
- Porta OTLP gRPC: 5081.
- Organização: default.
- Usuário administrador: quantum@fiap.com.br.
- Senha didática atual: Fiap@123.
- Diretório persistente: ./data.
- Rede interna Docker Compose: http://openobserve:5080 (serviço `openobserve` em `docker-compose.yml`).
- IP público: obtido através de curl https://checkip.amazonaws.com.

O OpenObserve deverá ser utilizado como backend central de observabilidade.

Não criar uma segunda instalação do OpenObserve.

### 2. Scripts solicitados

Criar dois scripts:

- [componente]_run.sh
- remove_[componente].sh

O script de instalação deverá:

1. Utilizar Bash com `set -Eeuo pipefail`.
2. Possuir todas as configurações diretamente no próprio arquivo `.sh`.
3. Não utilizar arquivos `.env`.
4. Verificar dependências e versões necessárias.
5. Instalar dependências ausentes quando apropriado.
6. Criar diretórios necessários.
7. Configurar e iniciar os serviços.
8. Configurar inicialização automática quando aplicável.
9. Integrar a telemetria com o OpenObserve.
10. Exibir informações de acesso, portas e comandos úteis.
11. Implementar verificações de saúde.
12. Exibir logs e erros relevantes durante a instalação.

O script de remoção deverá:

1. Parar os serviços.
2. Remover containers e recursos criados pelo componente.
3. Preservar dados por padrão.
4. Disponibilizar opção `--purge` para remoção definitiva.
5. Não remover recursos pertencentes a outros componentes.
6. Não remover ou modificar o OpenObserve.

### 3. Integração de observabilidade

Priorizar OpenTelemetry sempre que suportado.

Configurar exportação para o OpenObserve utilizando:

- OTLP HTTP: http://IP_PUBLICO:5080/api/default
- OTLP gRPC: IP_PUBLICO:5081
- Organização: default.
- Autenticação: Basic Auth quando aplicável.

Obter o IP público dinamicamente com:

```bash
curl -fsS https://checkip.amazonaws.com
```

Não utilizar localhost como endereço de integração entre máquinas diferentes.

Quando os componentes estiverem na mesma máquina, avaliar o uso de comunicação interna segura e adequada à topologia Docker.

Utilizar instrumentação nativa ou SDK oficial quando disponível.

Não inventar endpoints, variáveis de ambiente ou funcionalidades. Verificar a compatibilidade com as versões utilizadas.

Para RUM, utilizar um token específico de ingestão do browser. Nunca disponibilizar a senha administrativa no JavaScript.

### 4. Requisitos de qualidade

- Scripts idempotentes sempre que possível.
- Mensagens informativas com cores.
- Tratamento de erros.
- Verificação de portas ocupadas.
- Verificação de containers existentes.
- Não sobrescrever configurações existentes indevidamente.
- Não apagar dados automaticamente.
- Não instalar ferramentas desnecessárias.
- Preferir imagens oficiais e versões estáveis.
- Evitar dependências de serviços externos pagos.
- Priorizar soluções open source.

### 5. Entrega

Apresentar:

1. Código completo do script de instalação.
2. Código completo do script de remoção.
3. Comandos de execução.
4. Estrutura de diretórios.
5. Portas utilizadas.
6. Configuração de integração com OpenObserve.
7. Como validar se os dados estão chegando ao OpenObserve.
8. Exemplos de consultas ou dashboards para demonstrar o funcionamento.

Não apresentar apenas trechos de código. Entregar os scripts completos e prontos para utilização.

Manter o padrão visual e estrutural dos scripts existentes no laboratório.

---

## 6. Sugestão de evolução do laboratório

Após a instalação dos componentes, criar dashboards no OpenObserve para demonstrar cenários de observabilidade integrados.

| Dashboard | Objetivo |
|---|---|
| Infrastructure Overview (`Infra > Hosts`) | Saúde do Ubuntu (`host_name`, `os_type`, CPU, memória, disco, load) e Docker |
| Application Performance | Desempenho do Quarkus |
| Distributed Tracing | Rastreamento browser → Quarkus → Ollama |
| Web Experience | RUM e Core Web Vitals (`_rumdata`) |
| Synthetics & SLA | Disponibilidade e latência dos checks HTTP/TCP (`synthetics_reais`) |
| Pipelines & FinOps de Logs | Comparação bruto vs. filtrado (`default` vs. `logs_enriquecidos`) |
| LLM Observability *(pós-Ollama)* | Tokens, latência e consumo |
| Continuous Profiling *(pós-Ollama)* | Flamegraphs de CPU (`ctimer`) e Wall-clock (`wall`) |
| FinOps for AI | Custo estimado por modelo, aplicação e usuário |
| Logs Correlation | Correlação de logs e traces |

## 7. Cenários práticos para aulas

1. Validar a tela **Infra > Hosts** com métricas reais (`host_name`, `os_type`, CPU, memória, disco e load) via `resourcedetection`.
2. Simular saturação de CPU e memória no Ubuntu.
3. Executar tráfego sintético com `./sonda_sintetica.sh` (checks HTTP/TCP + mensagem didática sobre AIOps via `POST /apichat`).
4. Demonstrar redução de ruído e FinOps comparando `default` vs. `logs_enriquecidos` e `synthetics_results` vs. `synthetics_reais` com `./pipeline_run.sh`.
5. Demonstrar mascaramento LGPD e detecção de UX degradada em `_rumdata` (`aiops_mascaramento_lgpd_e_ux`).
6. Identificar gargalos de performance em uma aplicação Quarkus (traces, métricas e futuramente **Profiling** com `async-profiler`).
7. Identificar falhas em conexões WebSocket.
8. Correlacionar erros JavaScript do browser (RUM) com traces do backend.
9. Comparar latência e throughput de diferentes modelos Ollama e o efeito de espera de I/O no flamegraph (`-e ctimer` vs. `-e wall`).
10. Avaliar consumo de tokens e custo estimado de inferência.
11. Identificar impacto de modelos maiores no consumo de RAM e CPU/GPU.
12. Criar alertas para erros, latência e saturação de recursos.

**Objetivo final:** construir um ambiente integrado de observabilidade, APM, RUM e LLM Observability, permitindo demonstrar práticas de SRE, DevOps, FinOps e AIOps em um laboratório totalmente self-hosted e baseado em tecnologias open source.
