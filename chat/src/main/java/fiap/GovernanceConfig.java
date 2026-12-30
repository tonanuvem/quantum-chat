package fiap;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicReference;

import jakarta.enterprise.context.ApplicationScoped;

/**
 * Configuracao dinamica de governanca LLM (feature toggles em runtime).
 * Inicializada pelas variaveis de ambiente (bootstrap declarativo / GitOps) e
 * alteravel ao vivo via PUT /ollama/config (com auditoria no OpenObserve).
 */
@ApplicationScoped
public class GovernanceConfig {

    public static final Set<String> ALLOWED_PROMPT_VERSIONS = Set.of("v1", "v2", "v3");

    public record Snapshot(
            boolean captureContent,
            boolean guardrailsEnabled,
            boolean feedbackEnabled,
            String promptVersion,
            String source,
            String lastChangedBy,
            String lastReason) {

        public Map<String, Object> toMap(String defaultModel) {
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("defaultModel", defaultModel);
            m.put("captureContent", captureContent);
            m.put("guardrailsEnabled", guardrailsEnabled);
            m.put("feedbackEnabled", feedbackEnabled);
            m.put("promptVersion", promptVersion);
            m.put("source", source);
            m.put("lastChangedBy", lastChangedBy);
            m.put("lastReason", lastReason);
            m.put("allowedPromptVersions", ALLOWED_PROMPT_VERSIONS.stream().sorted().toList());
            return m;
        }
    }

    private final boolean defaultCaptureContent;
    private final boolean defaultGuardrailsEnabled;
    private final boolean defaultFeedbackEnabled;
    private final String defaultPromptVersion;
    private final String configApiKey;
    private final AtomicReference<Snapshot> current;

    public GovernanceConfig() {
        this.defaultCaptureContent = Boolean.parseBoolean(
                System.getenv().getOrDefault("OLLAMA_CAPTURE_CONTENT", "true"));
        this.defaultGuardrailsEnabled = Boolean.parseBoolean(
                System.getenv().getOrDefault("LLM_GUARDRAILS_ENABLED", "true"));
        this.defaultFeedbackEnabled = Boolean.parseBoolean(
                System.getenv().getOrDefault("LLM_FEEDBACK_ENABLED", "true"));
        this.defaultPromptVersion = sanitizePromptVersion(
                System.getenv().getOrDefault("LLM_PROMPT_VERSION", "v1"));
        this.configApiKey = System.getenv().getOrDefault("LLM_CONFIG_API_KEY", "").trim();
        this.current = new AtomicReference<>(new Snapshot(
                defaultCaptureContent,
                defaultGuardrailsEnabled,
                defaultFeedbackEnabled,
                defaultPromptVersion,
                "env",
                "bootstrap",
                "valores iniciais de ambiente"));
    }

    public Snapshot snapshot() {
        return current.get();
    }

    public boolean isAuthorized(String providedKey) {
        if (configApiKey.isEmpty()) {
            return true;
        }
        return configApiKey.equals(providedKey == null ? "" : providedKey.trim());
    }

    public Snapshot update(Boolean captureContent, Boolean guardrailsEnabled,
            Boolean feedbackEnabled, String promptVersion,
            String changedBy, String reason) {
        Snapshot prev = current.get();
        boolean nextCapture = captureContent != null ? captureContent : prev.captureContent();
        boolean nextGuardrails = guardrailsEnabled != null ? guardrailsEnabled : prev.guardrailsEnabled();
        boolean nextFeedback = feedbackEnabled != null ? feedbackEnabled : prev.feedbackEnabled();
        String nextPrompt = (promptVersion != null && !promptVersion.isBlank())
                ? sanitizePromptVersion(promptVersion)
                : prev.promptVersion();

        Snapshot updated = new Snapshot(
                nextCapture,
                nextGuardrails,
                nextFeedback,
                nextPrompt,
                "runtime",
                (changedBy == null || changedBy.isBlank()) ? "frontend" : changedBy.trim(),
                (reason == null || reason.isBlank()) ? "ajuste pelo modal" : reason.trim());
        current.set(updated);
        return updated;
    }

    public Snapshot resetToDefaults(String changedBy, String reason) {
        Snapshot reset = new Snapshot(
                defaultCaptureContent,
                defaultGuardrailsEnabled,
                defaultFeedbackEnabled,
                defaultPromptVersion,
                "env",
                (changedBy == null || changedBy.isBlank()) ? "frontend" : changedBy.trim(),
                (reason == null || reason.isBlank()) ? "reset para defaults de ambiente" : reason.trim());
        current.set(reset);
        return reset;
    }

    static String sanitizePromptVersion(String raw) {
        if (raw == null || raw.isBlank()) {
            return "v1";
        }
        String norm = raw.trim().toLowerCase();
        return ALLOWED_PROMPT_VERSIONS.contains(norm) ? norm : "v1";
    }
}
