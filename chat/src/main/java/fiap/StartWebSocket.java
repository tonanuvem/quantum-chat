package fiap;

import java.net.URI;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;
import java.util.stream.Stream;

import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.SpanKind;
import io.opentelemetry.api.trace.StatusCode;
import io.opentelemetry.api.trace.Tracer;
import io.opentelemetry.context.Scope;
import jakarta.enterprise.context.ApplicationScoped;
import jakarta.inject.Inject;
import jakarta.websocket.OnClose;
import jakarta.websocket.OnError;
import jakarta.websocket.OnMessage;
import jakarta.websocket.OnOpen;
import jakarta.websocket.Session;
import jakarta.websocket.server.PathParam;
import jakarta.websocket.server.ServerEndpoint;
import org.jboss.logging.Logger;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.ObjectMapper;

@ServerEndpoint("/chat/{username}")
@ApplicationScoped
public class StartWebSocket {

    private static final Logger LOG = Logger.getLogger(StartWebSocket.class);

    static final String OLLAMA_BASE_URL = System.getenv()
            .getOrDefault("OLLAMA_BASE_URL", "http://ollama:11434")
            .replaceAll("/+$", "");
    static final String DEFAULT_MODEL = System.getenv()
            .getOrDefault("OLLAMA_MODEL", "gemma2:2b");
    private static final int TIMEOUT_SECS = parsePositiveInt(
            System.getenv().get("OLLAMA_TIMEOUT_SECS"), 180);
    private static final int MAX_CONTENT_CHARS = 4000;

    private static final ObjectMapper MAPPER = new ObjectMapper();
    private static final HttpClient HTTP_CLIENT = HttpClient.newBuilder()
            .connectTimeout(Duration.ofSeconds(10))
            .build();
    private static final ScheduledExecutorService DOT_SCHEDULER =
            Executors.newSingleThreadScheduledExecutor(r -> {
                Thread t = new Thread(r, "ollama-thinking-indicator");
                t.setDaemon(true);
                return t;
            });
    // Executor single-thread para enviar fora da IO thread (Vert.x) e em ordem FIFO estrita
    private static final ExecutorService BROADCAST_EXECUTOR =
            Executors.newSingleThreadExecutor(r -> {
                Thread t = new Thread(r, "ws-broadcast-worker");
                t.setDaemon(true);
                return t;
            });

    @Inject
    Tracer tracer;

    @Inject
    GovernanceConfig governanceConfig;

    Map<String, Session> sessions = new ConcurrentHashMap<>();
    Map<String, String> conversations = new ConcurrentHashMap<>();

    private static int parsePositiveInt(String raw, int fallback) {
        if (raw == null || raw.isBlank()) {
            return fallback;
        }
        try {
            int val = Integer.parseInt(raw.trim());
            return val > 0 ? val : fallback;
        } catch (NumberFormatException e) {
            return fallback;
        }
    }

    private String decodeUsername(String raw) {
        if (raw == null || raw.isBlank()) {
            return "anonimo";
        }
        try {
            return URLDecoder.decode(raw, StandardCharsets.UTF_8).trim();
        } catch (Exception e) {
            return raw;
        }
    }

    @OnOpen
    public void onOpen(Session session, @PathParam("username") String rawUsername) {
        String username = decodeUsername(rawUsername);
        sessions.put(session.getId(), session);
        conversations.put(session.getId(), username + "-" + session.getId());
        LOG.infof("WebSocket conectado: user=%s session=%s", username, session.getId());
        broadcastJson(Map.of("type", "system", "text", "Usuário '" + username + "' entrou"));
    }

    @OnClose
    public void onClose(Session session, @PathParam("username") String rawUsername) {
        String username = decodeUsername(rawUsername);
        sessions.remove(session.getId());
        conversations.remove(session.getId());
        LOG.infof("WebSocket desconectado: user=%s session=%s", username, session.getId());
        broadcastJson(Map.of("type", "system", "text", "Usuário '" + username + "' saiu"));
    }

    @OnError
    public void onError(Session session, @PathParam("username") String rawUsername, Throwable throwable) {
        String username = decodeUsername(rawUsername);
        if (session != null) {
            sessions.remove(session.getId());
            conversations.remove(session.getId());
        }
        String msg = "Usuário :" + username + ": saiu com erro: " + throwable;

        // Registra o erro como span OTel (span_status = 'ERROR') para aparecer no dashboard de Traces
        Span span = tracer.spanBuilder("websocket.error")
                .setSpanKind(SpanKind.SERVER)
                .setAttribute("websocket.username", username)
                .startSpan();
        try (Scope scope = span.makeCurrent()) {
            span.recordException(throwable);
            span.setStatus(StatusCode.ERROR, msg);
            LOG.error(msg, throwable);
        } finally {
            span.end();
        }

        broadcastJson(Map.of("type", "system", "text", msg));
    }

    @OnMessage
    public void onMessage(Session session, String rawMessage, @PathParam("username") String rawUsername) {
        String username = decodeUsername(rawUsername);
        String convKey = session != null ? session.getId() : username;
        String prompt = rawMessage;
        String model = DEFAULT_MODEL;
        String responseLength = "curta";

        // Aceita JSON {"prompt":"...","model":"...","responseLength":"curta|media"} ou texto puro
        if (rawMessage != null && rawMessage.trim().startsWith("{")) {
            try {
                JsonNode node = MAPPER.readTree(rawMessage);
                if (node.hasNonNull("prompt")) {
                    prompt = node.get("prompt").asText();
                }
                if (node.hasNonNull("model")) {
                    String requested = node.get("model").asText().trim();
                    if (!requested.isEmpty()) {
                        model = requested;
                    }
                }
                if (node.hasNonNull("responseLength")) {
                    String len = node.get("responseLength").asText().trim().toLowerCase();
                    if ("media".equals(len) || "curta".equals(len)) {
                        responseLength = len;
                    }
                }
            } catch (Exception e) {
                LOG.debugf("Mensagem nao e JSON valido; tratando como texto puro.");
            }
        }

        if (prompt == null || prompt.isBlank()) {
            return;
        }

        String msgId = UUID.randomUUID().toString().substring(0, 8);
        GreetingResource.msgs.add(prompt);

        // Sempre executa fora da IO thread (evita "Cannot use the basic remote from an IO thread")
        broadcastJson(Map.of(
                "type", "user",
                "username", username,
                "model", model,
                "responseLength", responseLength,
                "text", prompt));
        broadcastJson(Map.of(
                "type", "bot_start",
                "id", msgId,
                "model", model,
                "responseLength", responseLength));

        chamarOllamaStreaming(msgId, username, conversations.getOrDefault(convKey, username + "-" + convKey), prompt, model, responseLength);
    }

    public void broadcast(String message) {
        BROADCAST_EXECUTOR.execute(() -> sendToAll(message));
    }

    private void broadcastJson(Map<String, Object> payload) {
        try {
            String json = MAPPER.writeValueAsString(payload);
            BROADCAST_EXECUTOR.execute(() -> sendToAll(json));
        } catch (Exception e) {
            LOG.warnf("Falha ao serializar evento WebSocket: %s", e.getMessage());
        }
    }

    private void sendToAll(String text) {
        sessions.values().forEach(s -> {
            if (!s.isOpen()) {
                return;
            }
            try {
                s.getBasicRemote().sendText(text);
            } catch (Exception e) {
                LOG.warnf("Falha ao enviar mensagem WebSocket: %s", e.getMessage());
            }
        });
    }

    // Integração assíncrona com LLM local (Ollama) + telemetria OTel/Logs para LLM Observability
    private void chamarOllamaStreaming(String msgId, String username, String conversationId,
            String prompt, String model, String responseLength) {
        final long startNanos = System.nanoTime();
        final AtomicBoolean primeiroToken = new AtomicBoolean(true);
        final AtomicBoolean iniciouResposta = new AtomicBoolean(false);
        final AtomicBoolean iniciouThinking = new AtomicBoolean(false);
        final AtomicInteger segundos = new AtomicInteger(0);
        final AtomicLong ttftMs = new AtomicLong(-1);
        final AtomicInteger inputTokens = new AtomicInteger(0);
        final AtomicInteger outputTokens = new AtomicInteger(0);
        final AtomicLong loadDurationMs = new AtomicLong(0);
        final AtomicLong promptEvalDurationMs = new AtomicLong(0);
        final AtomicLong evalDurationNs = new AtomicLong(0);
        final AtomicInteger thinkingChars = new AtomicInteger(0);
        final StringBuilder assistantBuf = new StringBuilder();
        final String[] doneReason = new String[] { "stop" };

        final GovernanceConfig.Snapshot cfg = governanceConfig.snapshot();
        final boolean captureContent = cfg.captureContent();
        final boolean guardrailsEnabled = cfg.guardrailsEnabled();
        final boolean feedbackEnabled = cfg.feedbackEnabled();

        final boolean isReasoning = model.toLowerCase().contains("deepseek-r1");
        final String systemPrompt;
        final int numPredict;
        final double temperature;
        if ("v2".equals(cfg.promptVersion())) {
            if ("media".equals(responseLength)) {
                systemPrompt = "Responda em português do Brasil usando: 1) definição direta em 1 frase; 2) exemplo prático em 2 frases; 3) benefício principal em 1 frase.";
                numPredict = isReasoning ? 640 : 280;
                temperature = 0.3;
            } else {
                systemPrompt = "Responda em português do Brasil em exatamente 1 frase objetiva com no máximo 25 palavras.";
                numPredict = isReasoning ? 300 : 80;
                temperature = 0.2;
            }
        } else if ("v3".equals(cfg.promptVersion())) {
            if ("media".equals(responseLength)) {
                systemPrompt = "Atue como especialista em SRE e AIOps. Responda em português do Brasil de forma didática, conectando o tema com observabilidade e impacto de negócio (4 a 5 frases).";
                numPredict = isReasoning ? 680 : 280;
                temperature = 0.35;
            } else {
                systemPrompt = "Atue como especialista em SRE e AIOps. Responda em português do Brasil em até 2 frases diretas, destacando o valor prático.";
                numPredict = isReasoning ? 320 : 100;
                temperature = 0.25;
            }
        } else if ("media".equals(responseLength)) {
            systemPrompt = "Responda em português do Brasil em 1 parágrafo claro e didático (4 a 6 frases), incluindo 1 exemplo prático.";
            numPredict = isReasoning ? 640 : 260;
            temperature = 0.4;
        } else {
            systemPrompt = "Responda em português do Brasil de forma direta e objetiva, em no máximo 2 frases curtas. Sem introduções longas.";
            numPredict = isReasoning ? 320 : 100;
            temperature = 0.3;
        }

        final String promptVersionTag = responseLength + "-" + cfg.promptVersion();
        final GuardrailsService.Result gr = GuardrailsService.checkInput(prompt, guardrailsEnabled);
        final String effectivePrompt = gr.sanitizedText();
        final String guardrailAction = gr.action().name().toLowerCase();
        final String guardrailReason = gr.reason();

        final Span span = tracer.spanBuilder("llm.generate")
                .setSpanKind(SpanKind.CLIENT)
                .setAttribute("gen_ai.operation.name", "chat")
                .setAttribute("gen_ai.provider.name", "ollama")
                .setAttribute("gen_ai.system", "ollama")
                .setAttribute("gen_ai.agent.name", "quantum-chat-ollama")
                .setAttribute("gen_ai.conversation.id", conversationId)
                .setAttribute("user.id", username)
                .setAttribute("gen_ai.request.model", model)
                .setAttribute("gen_ai.response.model", model)
                .setAttribute("gen_ai.request.stream", true)
                .setAttribute("gen_ai.request.temperature", temperature)
                .setAttribute("gen_ai.request.max_tokens", numPredict)
                .setAttribute("gen_ai.prompt.version", promptVersionTag)
                .setAttribute("llm.response_length", responseLength)
                .setAttribute("guardrail.enabled", guardrailsEnabled)
                .setAttribute("guardrail.triggered", gr.triggered())
                .setAttribute("guardrail.action", guardrailAction)
                .setAttribute("guardrail.reason", guardrailReason)
                .setAttribute("server.address", OLLAMA_BASE_URL)
                .startSpan();

        final String traceId = span.getSpanContext().getTraceId();

        if (captureContent) {
            try {
                String inputMessagesJson = MAPPER.writeValueAsString(java.util.List.of(
                        Map.of("role", "system", "parts", java.util.List.of(
                                Map.of("type", "text", "content", truncate(systemPrompt)))),
                        Map.of("role", "user", "parts", java.util.List.of(
                                Map.of("type", "text", "content", truncate(effectivePrompt))))));
                span.setAttribute("gen_ai.input.messages", inputMessagesJson);
            } catch (Exception ignored) {
            }
        }

        // Guardrail: bloqueia prompt injection antes de consumir CPU/tokens no Ollama
        if (gr.action() == GuardrailsService.Action.BLOCK_INJECTION) {
            try (Scope ignored = span.makeCurrent()) {
                span.setStatus(StatusCode.ERROR, "Guardrail blocked prompt injection");
                LOG.warnf(
                        "event=llm_guardrail model=%s status=blocked prompt_version=%s response_length=%s guardrail_action=%s guardrail_reason=%s user=%s",
                        model, promptVersionTag, responseLength, guardrailAction, guardrailReason, username);
            } finally {
                span.end();
            }
            broadcastJson(Map.of(
                    "type", "bot_error",
                    "id", msgId,
                    "text", "Guardrail ativado: solicitação bloqueada por possível tentativa de prompt injection."));
            return;
        }

        // Guardrail: registra mascaramento de PII e continua inferência com texto sanitizado
        if (gr.action() == GuardrailsService.Action.REDACT_PII) {
            try (Scope ignored = span.makeCurrent()) {
                LOG.warnf(
                        "event=llm_guardrail model=%s status=redacted prompt_version=%s response_length=%s guardrail_action=%s guardrail_reason=%s user=%s",
                        model, promptVersionTag, responseLength, guardrailAction, guardrailReason, username);
            }
        }

        final ScheduledFuture<?>[] dotTaskRef = new ScheduledFuture<?>[1];
        dotTaskRef[0] = DOT_SCHEDULER.scheduleAtFixedRate(() -> {
            if (!primeiroToken.get()) {
                stopIndicator(dotTaskRef[0]);
                return;
            }
            int elapsed = segundos.incrementAndGet();
            if (elapsed <= TIMEOUT_SECS) {
                broadcastJson(Map.of("type", "bot_dot", "id", msgId));
            } else if (primeiroToken.compareAndSet(true, false)) {
                broadcastJson(Map.of(
                        "type", "bot_error",
                        "id", msgId,
                        "text", "Timeout: o modelo " + model + " demorou mais de " + TIMEOUT_SECS + "s para responder."));
                stopIndicator(dotTaskRef[0]);
            }
        }, 1, 1, TimeUnit.SECONDS);

        String jsonBody;
        try {
            jsonBody = MAPPER.writeValueAsString(Map.of(
                    "model", model,
                    "system", systemPrompt,
                    "prompt", effectivePrompt,
                    "stream", true,
                    "options", Map.of("num_predict", numPredict, "temperature", temperature)));
        } catch (Exception e) {
            stopIndicator(dotTaskRef[0]);
            finishWithError(span, msgId, primeiroToken, model, startNanos, e,
                    "Erro ao serializar requisição para o Ollama.");
            return;
        }

        HttpRequest request = HttpRequest.newBuilder()
                .uri(URI.create(OLLAMA_BASE_URL + "/api/generate"))
                .header("Content-Type", "application/json")
                .timeout(Duration.ofSeconds(TIMEOUT_SECS))
                .POST(HttpRequest.BodyPublishers.ofString(jsonBody))
                .build();

        HTTP_CLIENT.sendAsync(request, HttpResponse.BodyHandlers.ofLines())
                .thenAccept(response -> {
                    try (Stream<String> lines = response.body()) {
                        if (response.statusCode() != 200) {
                            String errBody = lines.findFirst().orElse("HTTP " + response.statusCode());
                            stopIndicator(dotTaskRef[0]);
                            finishWithError(span, msgId, primeiroToken, model, startNanos,
                                    new IllegalStateException("Ollama HTTP " + response.statusCode() + ": " + errBody),
                                    "Ollama retornou HTTP " + response.statusCode());
                            return;
                        }

                        lines.forEach(line -> {
                            if (line == null || line.isBlank()) {
                                return;
                            }
                            try {
                                JsonNode node = MAPPER.readTree(line);
                                if (node.hasNonNull("error")) {
                                    throw new IllegalStateException(node.get("error").asText());
                                }

                                if (node.hasNonNull("thinking")) {
                                    String thinkToken = node.get("thinking").asText();
                                    if (!thinkToken.isEmpty()) {
                                        thinkingChars.addAndGet(thinkToken.length());
                                        if (iniciouThinking.compareAndSet(false, true)) {
                                            if (primeiroToken.compareAndSet(true, false)) {
                                                stopIndicator(dotTaskRef[0]);
                                            }
                                            broadcastJson(Map.of("type", "bot_thinking", "id", msgId));
                                        }
                                    }
                                }

                                if (node.hasNonNull("response")) {
                                    String token = node.get("response").asText();
                                    if (!token.isEmpty()) {
                                        if (assistantBuf.length() < MAX_CONTENT_CHARS) {
                                            assistantBuf.append(token);
                                        }
                                        if (iniciouResposta.compareAndSet(false, true)) {
                                            if (primeiroToken.compareAndSet(true, false)) {
                                                stopIndicator(dotTaskRef[0]);
                                            }
                                            long ttft = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startNanos);
                                            ttftMs.set(ttft);
                                            span.setAttribute("llm.ttft_ms", ttft);
                                            broadcastJson(Map.of("type", "bot_answer_start", "id", msgId));
                                        }
                                        broadcastJson(Map.of("type", "bot_token", "id", msgId, "text", token));
                                    }
                                }

                                if (node.path("done").asBoolean(false)) {
                                    inputTokens.set(node.path("prompt_eval_count").asInt(0));
                                    outputTokens.set(node.path("eval_count").asInt(0));
                                    loadDurationMs.set(node.path("load_duration").asLong(0) / 1_000_000L);
                                    promptEvalDurationMs.set(node.path("prompt_eval_duration").asLong(0) / 1_000_000L);
                                    evalDurationNs.set(node.path("eval_duration").asLong(0));
                                    String dr = node.path("done_reason").asText("");
                                    if (!dr.isBlank()) {
                                        doneReason[0] = dr;
                                    }
                                }
                            } catch (Exception parseEx) {
                                LOG.warnf("Erro no stream do Ollama (%s): %s", model, parseEx.getMessage());
                            }
                        });

                        stopIndicator(dotTaskRef[0]);
                        double totalMs = (System.nanoTime() - startNanos) / 1_000_000.0;
                        double tokPerSec = evalDurationNs.get() > 0
                                ? outputTokens.get() / (evalDurationNs.get() / 1_000_000_000.0)
                                : 0.0;

                        int totalTokens = inputTokens.get() + outputTokens.get();
                        double estCostUsd = estimateCostUsd(model, inputTokens.get(), outputTokens.get());

                        span.setAttribute("gen_ai.usage.input_tokens", inputTokens.get());
                        span.setAttribute("gen_ai.usage.output_tokens", outputTokens.get());
                        span.setAttribute("gen_ai.usage.total_tokens", totalTokens);
                        span.setAttribute("gen_ai.usage.cost", estCostUsd);
                        span.setAttribute("gen_ai.usage.cost_status", "estimated");
                        span.setAttribute("gen_ai.response.finish_reasons", "[\"" + doneReason[0] + "\"]");
                        span.setAttribute("llm.load_duration_ms", loadDurationMs.get());
                        span.setAttribute("llm.prompt_eval_duration_ms", promptEvalDurationMs.get());
                        span.setAttribute("llm.total_duration_ms", Math.round(totalMs));
                        span.setAttribute("llm.tokens_per_sec", tokPerSec);
                        span.setAttribute("llm.has_thinking", thinkingChars.get() > 0);
                        span.setAttribute("llm.thinking_chars", thinkingChars.get());
                        span.setAttribute("llm.response_chars", assistantBuf.length());

                        if (captureContent) {
                            try {
                                String safeOutput = GuardrailsService.sanitizeOutput(assistantBuf.toString(), guardrailsEnabled);
                                String outputMessagesJson = MAPPER.writeValueAsString(java.util.List.of(
                                        Map.of("role", "assistant",
                                                "finish_reason", doneReason[0],
                                                "parts", java.util.List.of(
                                                        Map.of("type", "text", "content", truncate(safeOutput))))));
                                span.setAttribute("gen_ai.output.messages", outputMessagesJson);
                            } catch (Exception ignored) {
                            }
                        }

                        try (Scope ignored = span.makeCurrent()) {
                            LOG.infof(
                                    "event=llm_generate model=%s status=ok response_length=%s prompt_version=%s guardrail_action=%s guardrail_reason=%s ttft_ms=%d total_ms=%.1f load_ms=%d input_tokens=%d output_tokens=%d tok_per_sec=%.2f",
                                    model, responseLength, promptVersionTag, guardrailAction, guardrailReason,
                                    ttftMs.get(), totalMs, loadDurationMs.get(),
                                    inputTokens.get(), outputTokens.get(), tokPerSec);
                        } finally {
                            span.end();
                        }

                        Map<String, Object> metrics = new LinkedHashMap<>();
                        metrics.put("type", "bot_metrics");
                        metrics.put("id", msgId);
                        metrics.put("traceId", traceId);
                        metrics.put("model", model);
                        metrics.put("responseLength", responseLength);
                        metrics.put("promptVersion", promptVersionTag);
                        metrics.put("guardrailAction", guardrailAction);
                        metrics.put("guardrailReason", guardrailReason);
                        metrics.put("feedbackEnabled", feedbackEnabled);
                        metrics.put("user", username);
                        metrics.put("ttftMs", Math.max(0, ttftMs.get()));
                        metrics.put("totalMs", Math.round(totalMs));
                        metrics.put("loadMs", loadDurationMs.get());
                        metrics.put("inputTokens", inputTokens.get());
                        metrics.put("outputTokens", outputTokens.get());
                        metrics.put("tokPerSec", Math.round(tokPerSec * 100.0) / 100.0);
                        broadcastJson(metrics);
                    }
                })
                .exceptionally(ex -> {
                    stopIndicator(dotTaskRef[0]);
                    finishWithError(span, msgId, primeiroToken, model, startNanos, ex,
                            "Falha na comunicação com o Ollama (" + OLLAMA_BASE_URL + ").");
                    return null;
                });
    }

    private String truncate(String s) {
        if (s == null) {
            return "";
        }
        return s.length() <= MAX_CONTENT_CHARS ? s : s.substring(0, MAX_CONTENT_CHARS) + "...[truncado]";
    }

    private double estimateCostUsd(String model, int inputTokens, int outputTokens) {
        String m = model == null ? "" : model.toLowerCase();
        double cin = 0.0001;
        double cout = 0.0002;
        if (m.contains("deepseek-r1")) {
            cin = 0.0006;
            cout = 0.0020;
        } else if (m.contains("phi4-mini")) {
            cin = 0.0003;
            cout = 0.0006;
        }
        return ((inputTokens / 1000.0) * cin) + ((outputTokens / 1000.0) * cout);
    }

    private void stopIndicator(ScheduledFuture<?> task) {
        if (task != null) {
            task.cancel(false);
        }
    }

    private void finishWithError(Span span, String msgId, AtomicBoolean primeiroToken, String model,
            long startNanos, Throwable ex, String userMessage) {
        double totalMs = (System.nanoTime() - startNanos) / 1_000_000.0;
        try (Scope ignored = span.makeCurrent()) {
            span.recordException(ex);
            span.setStatus(StatusCode.ERROR, ex.getMessage());
            LOG.errorf(ex, "event=llm_generate model=%s status=error total_ms=%.1f error=\"%s\"",
                    model, totalMs, ex.getMessage());
        } finally {
            span.end();
        }
        primeiroToken.compareAndSet(true, false);
        broadcastJson(Map.of("type", "bot_error", "id", msgId, "text", userMessage));
    }
}
