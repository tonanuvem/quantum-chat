package fiap;

import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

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
import jakarta.websocket.server.PathParam;
import jakarta.websocket.server.ServerEndpoint;
import jakarta.websocket.Session;
import org.jboss.logging.Logger;

@ServerEndpoint("/chat/{username}")         
@ApplicationScoped
public class StartWebSocket {

    private static final Logger LOG = Logger.getLogger(StartWebSocket.class);

    @Inject
    Tracer tracer;

    Map<String, Session> sessions = new ConcurrentHashMap<>(); 
    
    //@Inject
    //GreetingResource apichat;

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
        LOG.infof("WebSocket conectado: user=%s session=%s", username, session.getId());
        broadcast("Usuário \'" + username + "\' entrou" + "\n");
    }

    @OnClose
    public void onClose(Session session, @PathParam("username") String rawUsername) {
        String username = decodeUsername(rawUsername);
        sessions.remove(session.getId());
        LOG.infof("WebSocket desconectado: user=%s session=%s", username, session.getId());
        broadcast("Usuário :" + username + ": saiu" + "\n");
    }

    @OnError
    public void onError(Session session, @PathParam("username") String rawUsername, Throwable throwable) {
        String username = decodeUsername(rawUsername);
        if (session != null) {
            sessions.remove(session.getId());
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

        broadcast(msg + "\n");
    }

    @OnMessage
    public void onMessage(String message, @PathParam("username") String rawUsername) {
        String username = decodeUsername(rawUsername);
        broadcast(">> " + username + ": " + message + "\n");
        GreetingResource.msgs.add(message);
    }

    protected void broadcast(String message) {
        sessions.values().forEach(s -> {
            s.getAsyncRemote().sendObject(message, result ->  {
                if (result.getException() != null) {
                    System.out.println("Falha ao enviar a mensagem: " + result.getException());
                }
            });
        });
    }
}
