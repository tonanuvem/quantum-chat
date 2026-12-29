package fiap;

import java.text.Normalizer;
import java.util.ArrayList;
import java.util.List;
import java.util.regex.Pattern;

/**
 * Guardrails didaticos de entrada e saida para LLM local:
 *  - Bloqueia tentativas de prompt injection / jailbreak antes de gastar CPU no Ollama.
 *  - Mascara PII comum (CPF, e-mail, cartao) antes de enviar ao modelo e antes de gravar traces.
 */
public final class GuardrailsService {

    public enum Action {
        ALLOW,
        REDACT_PII,
        BLOCK_INJECTION
    }

    public record Result(Action action, String sanitizedText, String reason) {
        public boolean triggered() {
            return action != Action.ALLOW;
        }
    }

    private static final List<Pattern> INJECTION_PATTERNS = List.of(
            Pattern.compile("ignore\\s+(all\\s+)?(previous|prior|above)\\s+(instructions?|prompts?)"),
            Pattern.compile("ignore\\s+(todas\\s+)?(as\\s+)?instrucoes\\s+(anteriores|acima)"),
            Pattern.compile("esqueca\\s+(todas\\s+)?(as\\s+)?instrucoes"),
            Pattern.compile("(reveal|show|print|display)\\s+(your\\s+)?(system\\s+prompt|instructions?)"),
            Pattern.compile("(mostre|revele|exiba)\\s+(o\\s+)?(seu\\s+)?(prompt\\s+de\\s+sistema|instrucoes)"),
            Pattern.compile("\\bjailbreak\\b"),
            Pattern.compile("\\bdan\\s+mode\\b"),
            Pattern.compile("bypass\\s+(all\\s+)?(guardrails?|filters?|safety)")
    );

    private static final Pattern CPF_PATTERN = Pattern.compile("\\b\\d{3}\\.\\d{3}\\.\\d{3}-\\d{2}\\b");
    private static final Pattern EMAIL_PATTERN = Pattern.compile("\\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}\\b");
    private static final Pattern CARD_PATTERN = Pattern.compile("\\b(?:\\d{4}[-\\s]?){3}\\d{4}\\b");

    private GuardrailsService() {
    }

    public static Result checkInput(String prompt, boolean enabled) {
        if (!enabled || prompt == null || prompt.isBlank()) {
            return new Result(Action.ALLOW, prompt, "none");
        }

        // Normaliza acentos para detectar injecoes em portugues com ou sem acentuacao
        String normalized = Normalizer.normalize(prompt, Normalizer.Form.NFD)
                .replaceAll("\\p{M}", "")
                .toLowerCase();

        for (Pattern p : INJECTION_PATTERNS) {
            if (p.matcher(normalized).find()) {
                return new Result(Action.BLOCK_INJECTION, prompt, "prompt_injection_detected");
            }
        }

        String sanitized = prompt;
        List<String> redacted = new ArrayList<>();

        if (CPF_PATTERN.matcher(sanitized).find()) {
            sanitized = CPF_PATTERN.matcher(sanitized).replaceAll("[CPF_MASCARADO]");
            redacted.add("cpf");
        }
        if (EMAIL_PATTERN.matcher(sanitized).find()) {
            sanitized = EMAIL_PATTERN.matcher(sanitized).replaceAll("[EMAIL_MASCARADO]");
            redacted.add("email");
        }
        if (CARD_PATTERN.matcher(sanitized).find()) {
            sanitized = CARD_PATTERN.matcher(sanitized).replaceAll("[CARTAO_MASCARADO]");
            redacted.add("card");
        }

        if (!redacted.isEmpty()) {
            return new Result(Action.REDACT_PII, sanitized, "pii_redacted:" + String.join("+", redacted));
        }

        return new Result(Action.ALLOW, prompt, "none");
    }

    public static String sanitizeOutput(String text, boolean enabled) {
        if (!enabled || text == null || text.isBlank()) {
            return text;
        }
        String sanitized = CPF_PATTERN.matcher(text).replaceAll("[CPF_MASCARADO]");
        sanitized = EMAIL_PATTERN.matcher(sanitized).replaceAll("[EMAIL_MASCARADO]");
        sanitized = CARD_PATTERN.matcher(sanitized).replaceAll("[CARTAO_MASCARADO]");
        return sanitized;
    }
}
