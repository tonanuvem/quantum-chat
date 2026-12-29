# OpenObserve (O2) – FIAP Observabilidade para QUANTUM

Laboratório de observabilidade self-hosted baseado em Ubuntu, Docker e OpenObserve OSS.

O objetivo é construir um ambiente prático para monitoramento de infraestrutura, aplicações distribuídas, experiência do usuário e aplicações com Inteligência Artificial Generativa (LLMs).

## 1. Arquitetura do laboratório

O OpenObserve será o backend central de observabilidade, recebendo métricas, logs e traces dos demais componentes.

| Componente | Tecnologia | Sinais |
|---|---|---|
| Observability Backend | OpenObserve OSS | Metrics, Logs, Traces, RUM |
| Infrastructure | Ubuntu Linux | Metrics, Logs |
| Containers | Docker | Metrics, Logs |
| Application Backend | Java + Quarkus | Traces, Metrics, Logs |
| Real User Monitoring | HTML + JavaScript | RUM, Errors, Performance |
| LLM | Ollama | Metrics, Logs, Traces |
| Telemetry | OpenTelemetry Collector | Metrics, Logs, Traces |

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

```bash
chmod +x openobserve_run.sh remove_openobserve.sh

./openobserve_run.sh
```

O script realiza:

- Verificação das dependências.
- Identificação do IP público via `checkip.amazonaws.com`.
- Download da imagem OpenObserve OSS.
- Criação do container.
- Configuração das credenciais administrativas.
- Persistência dos dados em diretório local.
- Verificação da inicialização.
- Exibição dos endereços de acesso.

### Acesso

| Parâmetro | Valor |
|---|---|
| URL | http://IP_PUBLICO:5080 |
| Usuário | root@example.com |
| Senha | fiap |
| HTTP / API / OTLP | 5080 |
| OTLP gRPC | 5081 |
| Persistência | ./data |

**Importante:** a senha é didática e inadequada para ambientes expostos. A versão utilizada pode exigir uma senha mais forte. Utilize regras restritivas no Security Group e não exponha a interface administrativa publicamente.

### Remoção

Remover somente o container:

```bash
./remove_openobserve.sh
```

Remover container e dados persistentes:

```bash
./remove_openobserve.sh --purge
```

## 3. Estrutura planejada do repositório

```text
openobserve-lab/
│
├── README.md
│
├── openobserve_run.sh
├── remove_openobserve.sh
│
├── otel_collector_run.sh
├── remove_otel_collector.sh
│
├── quarkus_chat_run.sh
├── remove_quarkus_chat.sh
│
├── rum_web_run.sh
├── remove_rum_web.sh
│
├── ollama_run.sh
├── remove_ollama.sh
│
└── data/
    └── openobserve/
```

Cada componente deverá possuir scripts independentes de instalação, inicialização e remoção.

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

Tecnologia sugerida: OpenTelemetry Collector com receivers para host metrics, journald e Docker.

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

### 4.4 Ollama – LLM Observability

Objetivo: demonstrar monitoramento de modelos de linguagem executados localmente.

Tecnologias:

- Ollama.
- Python.
- OpenTelemetry.
- OpenObserve.

Indicadores:

- Model name.
- Inference latency.
- Input tokens.
- Output tokens.
- Tokens per second.
- Time to First Token (TTFT).
- Requests per model.
- Errors and timeouts.
- GPU utilization, quando disponível.
- CPU and RAM consumption.
- Model loading time.

O laboratório deverá permitir comparar modelos e observar o impacto do tamanho dos modelos no consumo de infraestrutura.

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
- Usuário administrador: root@example.com.
- Senha didática atual: fiap.
- Diretório persistente: ./data.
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
| Infrastructure Overview | Saúde do Ubuntu e Docker |
| Application Performance | Desempenho do Quarkus |
| Distributed Tracing | Rastreamento browser → Quarkus → Ollama |
| Web Experience | RUM e Core Web Vitals |
| LLM Observability | Tokens, latência e consumo |
| FinOps for AI | Custo estimado por modelo, aplicação e usuário |
| Logs Correlation | Correlação de logs e traces |

## 7. Cenários práticos para aulas

1. Simular saturação de CPU e memória no Ubuntu.
2. Identificar gargalos de performance em uma aplicação Quarkus.
3. Identificar falhas em conexões WebSocket.
4. Correlacionar erros JavaScript do browser com traces do backend.
5. Comparar latência e throughput de diferentes modelos Ollama.
6. Avaliar consumo de tokens e custo estimado de inferência.
7. Identificar impacto de modelos maiores no consumo de RAM e GPU.
8. Criar alertas para erros, latência e saturação de recursos.

**Objetivo final:** construir um ambiente integrado de observabilidade, APM, RUM e LLM Observability, permitindo demonstrar práticas de SRE, DevOps, FinOps e AIOps em um laboratório totalmente self-hosted e baseado em tecnologias open source.
