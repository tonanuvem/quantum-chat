package fiap;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.atomic.AtomicBoolean;

import jakarta.ws.rs.Consumes;
import jakarta.ws.rs.GET;
import jakarta.ws.rs.POST;
import jakarta.ws.rs.PathParam;
import jakarta.ws.rs.Produces;
import jakarta.ws.rs.core.MediaType;
import jakarta.ws.rs.core.Response;
import org.jboss.logging.Logger;

@jakarta.ws.rs.Path("/profiling")
public class ProfilingResource {

    private static final Logger LOG = Logger.getLogger(ProfilingResource.class);
    private static final String ASPROF_BIN = "/opt/async-profiler/bin/asprof";
    private static final Path OUT_DIR = Path.of("/tmp/profiling");
    private static final Set<String> ALLOWED_EVENTS = Set.of("ctimer", "wall", "alloc", "itimer");

    private static final String OTLP_PROFILES_URL = System.getenv()
            .getOrDefault("OTLP_PROFILES_URL", "http://openobserve:5080/api/default/v1development/profiles");
    private static final String OTLP_PROFILES_AUTH = System.getenv()
            .getOrDefault("OTLP_PROFILES_AUTH", "Basic cXVhbnR1bUBmaWFwLmNvbS5icjpGaWFwQDEyMw==");

    private static final HttpClient HTTP_CLIENT = HttpClient.newBuilder()
            .connectTimeout(Duration.ofSeconds(5))
            .build();

    private static final AtomicBoolean RUNNING = new AtomicBoolean(false);
    private static final List<Map<String, Object>> CAPTURES = new CopyOnWriteArrayList<>();

    @POST
    @jakarta.ws.rs.Path("/capture")
    @Consumes(MediaType.APPLICATION_JSON)
    @Produces(MediaType.APPLICATION_JSON)
    public Response startCapture(Map<String, Object> body) {
        if (!Files.isExecutable(Path.of(ASPROF_BIN))) {
            return Response.status(Response.Status.SERVICE_UNAVAILABLE)
                    .entity(Map.of("error", "async-profiler nao encontrado em " + ASPROF_BIN))
                    .build();
        }

        String event = "ctimer";
        int durationSecs = 10;
        if (body != null) {
            if (body.get("event") instanceof String ev && ALLOWED_EVENTS.contains(ev.trim().toLowerCase())) {
                event = ev.trim().toLowerCase();
            }
            if (body.get("durationSecs") instanceof Number n) {
                durationSecs = Math.max(5, Math.min(60, n.intValue()));
            }
        }

        if (!RUNNING.compareAndSet(false, true)) {
            return Response.status(Response.Status.CONFLICT)
                    .entity(Map.of("error", "Ja existe uma captura de profiling em andamento."))
                    .build();
        }

        String id = String.valueOf(System.currentTimeMillis());
        final String chosenEvent = event;
        final int chosenDuration = durationSecs;

        Map<String, Object> record = new LinkedHashMap<>();
        record.put("id", id);
        record.put("event", chosenEvent);
        record.put("durationSecs", chosenDuration);
        record.put("status", "running");
        record.put("createdAt", Instant.now().toString());
        record.put("flamegraphUrl", "/profiling/flamegraph/" + id);
        record.put("sentToO2", false);
        CAPTURES.add(0, record);
        if (CAPTURES.size() > 10) {
            CAPTURES.remove(CAPTURES.size() - 1);
        }

        CompletableFuture.runAsync(() -> runCapture(record, id, chosenEvent, chosenDuration));
        return Response.accepted(record).build();
    }

    @GET
    @jakarta.ws.rs.Path("/status")
    @Produces(MediaType.APPLICATION_JSON)
    public Map<String, Object> status() {
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("available", Files.isExecutable(Path.of(ASPROF_BIN)));
        out.put("running", RUNNING.get());
        out.put("pid", ProcessHandle.current().pid());
        out.put("otlpProfilesUrl", OTLP_PROFILES_URL);
        out.put("captures", new ArrayList<>(CAPTURES));
        return out;
    }

    @GET
    @jakarta.ws.rs.Path("/flamegraph/{id}")
    @Produces(MediaType.TEXT_HTML)
    public Response getFlamegraph(@PathParam("id") String id) {
        if (!id.matches("\\d+")) {
            return Response.status(Response.Status.BAD_REQUEST).entity("ID invalido").build();
        }
        Path file = OUT_DIR.resolve("flamegraph-" + id + ".html");
        if (!Files.exists(file)) {
            return Response.status(Response.Status.NOT_FOUND).entity("Flamegraph nao encontrado").build();
        }
        try {
            return Response.ok(Files.readString(file), MediaType.TEXT_HTML_TYPE).build();
        } catch (Exception e) {
            return Response.serverError().entity("Erro ao ler flamegraph: " + e.getMessage()).build();
        }
    }

    private void runCapture(Map<String, Object> record, String id, String event, int durationSecs) {
        try {
            Files.createDirectories(OUT_DIR);
            String pid = String.valueOf(ProcessHandle.current().pid());
            Path htmlFile = OUT_DIR.resolve("flamegraph-" + id + ".html");
            Path otlpFile = OUT_DIR.resolve("profile-" + id + ".pb");

            // Captura flamegraph HTML interativo (e na sequencia OTLP para OpenObserve)
            int codeHtml = execAsprof("-d", String.valueOf(durationSecs), "-e", event,
                    "-o", "flamegraph", "-f", htmlFile.toString(), pid);
            if (codeHtml != 0) {
                throw new IllegalStateException("asprof flamegraph falhou (exit=" + codeHtml + ")");
            }
            record.put("flamegraphBytes", Files.size(htmlFile));

            int codeOtlp = execAsprof("-d", "5", "-e", event, "--total",
                    "-o", "otlp", "-f", otlpFile.toString(), pid);
            if (codeOtlp == 0 && Files.exists(otlpFile)) {
                record.put("otlpBytes", Files.size(otlpFile));
                int httpCode = uploadOtlp(otlpFile);
                record.put("otlpHttpStatus", httpCode);
                record.put("sentToO2", httpCode >= 200 && httpCode < 300);
            } else {
                LOG.warnf("Captura OTLP falhou (exit=%d), mas flamegraph HTML foi gerado.", codeOtlp);
            }

            record.put("status", "done");
            LOG.infof("event=profiling_capture id=%s event_type=%s duration_s=%d sent_to_o2=%s",
                    id, event, durationSecs, record.get("sentToO2"));
        } catch (Exception e) {
            record.put("status", "error");
            record.put("error", String.valueOf(e.getMessage()));
            LOG.errorf(e, "event=profiling_capture id=%s status=error", id);
        } finally {
            RUNNING.set(false);
        }
    }

    private int execAsprof(String... args) throws Exception {
        List<String> cmd = new ArrayList<>();
        cmd.add(ASPROF_BIN);
        cmd.addAll(List.of(args));
        Process p = new ProcessBuilder(cmd)
                .redirectErrorStream(true)
                .start();
        String output = new String(p.getInputStream().readAllBytes());
        int code = p.waitFor();
        if (code != 0) {
            LOG.warnf("asprof exit=%d output=%s", code, output.trim());
        }
        return code;
    }

    private int uploadOtlp(Path otlpFile) throws Exception {
        byte[] payload = ensureLinkTableZero(Files.readAllBytes(otlpFile));
        HttpRequest.Builder builder = HttpRequest.newBuilder()
                .uri(URI.create(OTLP_PROFILES_URL))
                .header("Content-Type", "application/x-protobuf")
                .timeout(Duration.ofSeconds(10))
                .POST(HttpRequest.BodyPublishers.ofByteArray(payload));
        if (OTLP_PROFILES_AUTH != null && !OTLP_PROFILES_AUTH.isBlank()) {
            builder.header("Authorization", OTLP_PROFILES_AUTH);
        }
        HttpResponse<Void> resp = HTTP_CLIENT.send(builder.build(), HttpResponse.BodyHandlers.discarding());
        return resp.statusCode();
    }

    /**
     * Compatibilidade async-profiler 4.6 -> OpenObserve v1.3.0:
     * OpenObserve exige dictionary.link_table[0] vazio (zero value, field 4 bytes len=0).
     */
    private byte[] ensureLinkTableZero(byte[] src) {
        try {
            java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream(src.length + 8);
            int i = 0;
            while (i < src.length) {
                int[] tagRes = readVarint(src, i);
                int tag = tagRes[0];
                i = tagRes[1];
                int fn = tag >>> 3;
                int wt = tag & 7;
                if (wt != 2) {
                    return src;
                }
                int[] lenRes = readVarint(src, i);
                int len = lenRes[0];
                i = lenRes[1];
                byte[] payload = java.util.Arrays.copyOfRange(src, i, i + len);
                i += len;
                if (fn == 2 && hasNonEmptyLinkWithoutZeroFirst(payload)) {
                    byte[] patched = new byte[payload.length + 2];
                    patched[0] = 0x22; // tag = (4 << 3) | 2
                    patched[1] = 0x00; // len = 0
                    System.arraycopy(payload, 0, patched, 2, payload.length);
                    writeVarint(out, tag);
                    writeVarint(out, patched.length);
                    out.write(patched);
                } else {
                    writeVarint(out, tag);
                    writeVarint(out, len);
                    out.write(payload);
                }
            }
            return out.toByteArray();
        } catch (Exception e) {
            return src;
        }
    }

    private boolean hasNonEmptyLinkWithoutZeroFirst(byte[] dict) {
        int i = 0;
        boolean seenLink = false;
        while (i < dict.length) {
            int[] tagRes = readVarint(dict, i);
            int fn = tagRes[0] >>> 3;
            int wt = tagRes[0] & 7;
            i = tagRes[1];
            if (wt == 0) {
                i = readVarint(dict, i)[1];
            } else if (wt == 2) {
                int[] lenRes = readVarint(dict, i);
                int len = lenRes[0];
                i = lenRes[1] + len;
                if (fn == 4) {
                    if (!seenLink) {
                        return len > 0;
                    }
                    seenLink = true;
                }
            } else if (wt == 1) {
                i += 8;
            } else if (wt == 5) {
                i += 4;
            } else {
                return false;
            }
        }
        return false;
    }

    private int[] readVarint(byte[] b, int idx) {
        int val = 0;
        int shift = 0;
        while (true) {
            int x = b[idx++] & 0xff;
            val |= (x & 0x7f) << shift;
            if ((x & 0x80) == 0) {
                return new int[] { val, idx };
            }
            shift += 7;
        }
    }

    private void writeVarint(java.io.ByteArrayOutputStream out, int v) {
        while (true) {
            int c = v & 0x7f;
            v >>>= 7;
            if (v != 0) {
                out.write(c | 0x80);
            } else {
                out.write(c);
                return;
            }
        }
    }
}
