package fiap;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.SpanKind;
import io.opentelemetry.api.trace.StatusCode;
import io.opentelemetry.api.trace.Tracer;
import io.opentelemetry.context.Scope;
import jakarta.inject.Inject;
import jakarta.ws.rs.Consumes;
import jakarta.ws.rs.GET;
import jakarta.ws.rs.POST;
import jakarta.ws.rs.Path;
import jakarta.ws.rs.Produces;
import jakarta.ws.rs.core.MediaType;
import jakarta.ws.rs.core.Response;
import org.jboss.logging.Logger;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.ObjectMapper;

@Path("/ollama")
public class OllamaResource {

    private static final Logger LOG = Logger.getLogger(OllamaResource.class);
    private static final ObjectMapper MAPPER = new ObjectMapper();
    private static final HttpClient HTTP_CLIENT = HttpClient.newBuilder()
            .connectTimeout(Duration.ofSeconds(5))
            .build();

    @Inject
    Tracer tracer;

    @GET
    @Path("/config")
    @Produces(MediaType.APPLICATION_JSON)
    public Map<String, Object> getConfig() {
        Map<String, Object> cfg = new LinkedHashMap<>();
        cfg.put("defaultModel", StartWebSocket.DEFAULT_MODEL);
        cfg.put("captureContent", StartWebSocket.CAPTURE_CONTENT);
        cfg.put("promptVersion", StartWebSocket.PROMPT_VERSION);
        cfg.put("guardrailsEnabled", StartWebSocket.GUARDRAILS_ENABLED);
        cfg.put("feedbackEnabled", StartWebSocket.FEEDBACK_ENABLED);
        return cfg;
    }

    /**
     * Registra feedback explicito de qualidade do usuario (thumbs up/down)
     * correlacionado ao trace_id/modelo/versao de prompt no OpenObserve.
     */
    @POST
    @Path("/feedback")
    @Consumes(MediaType.APPLICATION_JSON)
    @Produces(MediaType.APPLICATION_JSON)
    public Response submitFeedback(Map<String, Object> body) {
        if (!StartWebSocket.FEEDBACK_ENABLED) {
            return Response.status(Response.Status.FORBIDDEN)
                    .entity(Map.of("status", "disabled", "message", "Feedback desabilitado via LLM_FEEDBACK_ENABLED=false"))
                    .build();
        }
        if (body == null) {
            return Response.status(Response.Status.BAD_REQUEST)
                    .entity(Map.of("error", "Corpo JSON obrigatorio"))
                    .build();
        }

        int score = 0;
        if (body.get("score") instanceof Number n) {
            score = n.intValue() >= 0 ? 1 : -1;
        }
        if (score == 0) {
            return Response.status(Response.Status.BAD_REQUEST)
                    .entity(Map.of("error", "Campo score deve ser 1 (positivo) ou -1 (negativo)"))
                    .build();
        }

        String model = strOrDefault(body.get("model"), StartWebSocket.DEFAULT_MODEL);
        String traceId = strOrDefault(body.get("traceId"), "unknown");
        String promptVersion = strOrDefault(body.get("promptVersion"), StartWebSocket.PROMPT_VERSION);
        String responseLength = strOrDefault(body.get("responseLength"), "curta");
        String user = strOrDefault(body.get("user"), "anonimo");
        String comment = strOrDefault(body.get("comment"), "");

        Span span = tracer.spanBuilder("llm.feedback")
                .setSpanKind(SpanKind.INTERNAL)
                .setAttribute("gen_ai.system", "ollama")
                .setAttribute("gen_ai.request.model", model)
                .setAttribute("gen_ai.prompt.version", promptVersion)
                .setAttribute("llm.response_length", responseLength)
                .setAttribute("llm.feedback.score", score)
                .setAttribute("llm.feedback.trace_id", traceId)
                .setAttribute("user.id", user)
                .startSpan();

        try (Scope ignored = span.makeCurrent()) {
            LOG.infof(
                    "event=llm_feedback model=%s status=ok score=%d prompt_version=%s response_length=%s target_trace_id=%s user=%s comment=\"%s\"",
                    model, score, promptVersion, responseLength, traceId, user,
                    comment.replace("\"", "'"));
        } finally {
            span.end();
        }

        return Response.ok(Map.of(
                "status", "recorded",
                "score", score,
                "model", model,
                "traceId", traceId,
                "promptVersion", promptVersion)).build();
    }

    private String strOrDefault(Object v, String fallback) {
        if (v instanceof String s && !s.isBlank()) {
            return s.trim();
        }
        return fallback;
    }

    @GET
    @Path("/models")
    @Produces(MediaType.APPLICATION_JSON)
    public Map<String, Object> listModels() {
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("baseUrl", StartWebSocket.OLLAMA_BASE_URL);
        out.put("defaultModel", StartWebSocket.DEFAULT_MODEL);

        List<Map<String, Object>> models = new ArrayList<>();
        try {
            HttpRequest req = HttpRequest.newBuilder()
                    .uri(URI.create(StartWebSocket.OLLAMA_BASE_URL + "/api/tags"))
                    .timeout(Duration.ofSeconds(3))
                    .GET()
                    .build();

            HttpResponse<String> resp = HTTP_CLIENT.send(req, HttpResponse.BodyHandlers.ofString());
            if (resp.statusCode() == 200) {
                JsonNode root = MAPPER.readTree(resp.body());
                for (JsonNode m : root.path("models")) {
                    Map<String, Object> item = new LinkedHashMap<>();
                    item.put("name", m.path("name").asText(""));
                    item.put("parameterSize", m.path("details").path("parameter_size").asText(""));
                    item.put("quantization", m.path("details").path("quantization_level").asText(""));
                    double sizeGb = m.path("size").asLong(0) / (1024.0 * 1024.0 * 1024.0);
                    item.put("sizeGb", Math.round(sizeGb * 100.0) / 100.0);
                    models.add(item);
                }
                out.put("available", true);
            } else {
                out.put("available", false);
                out.put("error", "HTTP " + resp.statusCode());
            }
        } catch (Exception e) {
            LOG.debugf("Ollama indisponivel em %s: %s", StartWebSocket.OLLAMA_BASE_URL, e.getMessage());
            out.put("available", false);
            out.put("error", e.getMessage());
        }

        out.put("models", models);
        return out;
    }

    /**
     * Aquece o modelo selecionado (carrega os pesos em RAM com 0 tokens gerados)
     * e registra a métrica de cold start separada das métricas de inferência.
     */
    @POST
    @Path("/warmup")
    @Consumes(MediaType.APPLICATION_JSON)
    @Produces(MediaType.APPLICATION_JSON)
    public Response warmup(Map<String, Object> body) {
        String model = StartWebSocket.DEFAULT_MODEL;
        if (body != null && body.get("model") instanceof String s && !s.isBlank()) {
            model = s.trim();
        }

        long startNanos = System.nanoTime();
        Span span = tracer.spanBuilder("llm.warmup")
                .setSpanKind(SpanKind.CLIENT)
                .setAttribute("gen_ai.system", "ollama")
                .setAttribute("gen_ai.request.model", model)
                .setAttribute("server.address", StartWebSocket.OLLAMA_BASE_URL)
                .startSpan();

        try (Scope ignored = span.makeCurrent()) {
            String jsonBody = MAPPER.writeValueAsString(Map.of(
                    "model", model,
                    "prompt", "",
                    "stream", false,
                    "keep_alive", "5m"));

            HttpRequest req = HttpRequest.newBuilder()
                    .uri(URI.create(StartWebSocket.OLLAMA_BASE_URL + "/api/generate"))
                    .header("Content-Type", "application/json")
                    .timeout(Duration.ofSeconds(180))
                    .POST(HttpRequest.BodyPublishers.ofString(jsonBody))
                    .build();

            HttpResponse<String> resp = HTTP_CLIENT.send(req, HttpResponse.BodyHandlers.ofString());
            double wallMs = (System.nanoTime() - startNanos) / 1_000_000.0;

            if (resp.statusCode() != 200) {
                String errMsg = "HTTP " + resp.statusCode() + ": " + resp.body();
                span.setStatus(StatusCode.ERROR, errMsg);
                LOG.errorf("event=llm_warmup model=%s status=error total_ms=%.1f error=\"%s\"",
                        model, wallMs, errMsg);
                return Response.status(Response.Status.BAD_GATEWAY)
                        .entity(Map.of("status", "error", "model", model, "error", errMsg))
                        .build();
            }

            JsonNode root = MAPPER.readTree(resp.body());
            long loadDurationMs = root.path("load_duration").asLong(0) / 1_000_000L;
            span.setAttribute("llm.load_duration_ms", loadDurationMs);
            span.setAttribute("llm.warmup_total_ms", Math.round(wallMs));

            LOG.infof("event=llm_warmup model=%s status=ok load_ms=%d total_ms=%.1f",
                    model, loadDurationMs, wallMs);

            Map<String, Object> result = new LinkedHashMap<>();
            result.put("status", "warm");
            result.put("model", model);
            result.put("loadDurationMs", loadDurationMs);
            result.put("totalDurationMs", Math.round(wallMs));
            return Response.ok(result).build();
        } catch (Exception e) {
            double wallMs = (System.nanoTime() - startNanos) / 1_000_000.0;
            span.recordException(e);
            span.setStatus(StatusCode.ERROR, e.getMessage());
            LOG.errorf(e, "event=llm_warmup model=%s status=error total_ms=%.1f error=\"%s\"",
                    model, wallMs, e.getMessage());
            return Response.status(Response.Status.BAD_GATEWAY)
                    .entity(Map.of("status", "error", "model", model, "error", String.valueOf(e.getMessage())))
                    .build();
        } finally {
            span.end();
        }
    }
}
