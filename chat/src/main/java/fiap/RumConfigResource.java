package fiap;

import jakarta.ws.rs.GET;
import jakarta.ws.rs.Path;
import jakarta.ws.rs.Produces;
import jakarta.ws.rs.core.MediaType;
import java.util.Map;

/**
 * Expoe apenas o token publico de RUM (clientToken) para o browser,
 * sem hardcode no HTML/Git e sem expor credenciais administrativas.
 */
@Path("/rum-config.json")
public class RumConfigResource {

    @GET
    @Produces(MediaType.APPLICATION_JSON)
    public Map<String, Object> config() {
        String token = System.getenv().getOrDefault("RUM_CLIENT_TOKEN", "");
        String org = System.getenv().getOrDefault("RUM_ORG", "default");
        return Map.of(
            "enabled", !token.isBlank(),
            "clientToken", token,
            "org", org,
            "applicationId", "quantum-chat-web",
            "service", "quantum-chat-web"
        );
    }
}
