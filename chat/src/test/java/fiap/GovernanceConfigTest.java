package fiap;

import org.junit.jupiter.api.Test;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

class GovernanceConfigTest {

    @Test
    void updatesAndResetsRuntimeFlags() {
        GovernanceConfig cfg = new GovernanceConfig();
        GovernanceConfig.Snapshot before = cfg.snapshot();
        assertEquals("env", before.source());

        GovernanceConfig.Snapshot updated = cfg.update(false, false, false, "v2", "prof_fiap", "demo LGPD");
        assertFalse(updated.captureContent());
        assertFalse(updated.guardrailsEnabled());
        assertFalse(updated.feedbackEnabled());
        assertEquals("v2", updated.promptVersion());
        assertEquals("runtime", updated.source());
        assertEquals("prof_fiap", updated.lastChangedBy());

        GovernanceConfig.Snapshot reset = cfg.resetToDefaults("prof_fiap", "restaurar");
        assertEquals("env", reset.source());
        assertEquals(before.captureContent(), reset.captureContent());
        assertEquals(before.guardrailsEnabled(), reset.guardrailsEnabled());
        assertEquals(before.promptVersion(), reset.promptVersion());
    }

    @Test
    void sanitizesInvalidPromptVersionToV1() {
        assertEquals("v1", GovernanceConfig.sanitizePromptVersion("invalid"));
        assertEquals("v2", GovernanceConfig.sanitizePromptVersion("V2"));
        assertEquals("v3", GovernanceConfig.sanitizePromptVersion(" v3 "));
    }

    @Test
    void authorizesWhenNoApiKeyConfigured() {
        GovernanceConfig cfg = new GovernanceConfig();
        assertTrue(cfg.isAuthorized(null));
    }
}
