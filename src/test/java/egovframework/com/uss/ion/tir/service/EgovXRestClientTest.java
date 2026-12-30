package egovframework.com.uss.ion.tir.service;

import static java.nio.charset.StandardCharsets.UTF_8;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.net.InetSocketAddress;
import java.util.Base64;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.mock.web.MockHttpSession;
import org.springframework.web.client.HttpStatusCodeException;
import org.springframework.web.client.ResourceAccessException;
import org.springframework.web.util.UriComponentsBuilder;

import com.sun.net.httpserver.Headers;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

class EgovXRestClientTest {

    private record Request(String method, String uri, Headers headers, String body) {
    }

    private HttpServer server;
    private String baseUrl;
    private volatile Request request;
    private final MockHttpSession session = new MockHttpSession();

    @BeforeEach
    void startServer() throws IOException {
        server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        baseUrl = "http://127.0.0.1:" + server.getAddress().getPort() + "/2";
        server.start();
    }

    @AfterEach
    void stopServer() {
        server.stop(0);
    }

    private void respond(int status, String json) {
        server.createContext("/", exchange -> {
            try (exchange) {
                request = new Request(exchange.getRequestMethod(), exchange.getRequestURI().toASCIIString(),
                        exchange.getRequestHeaders(), new String(exchange.getRequestBody().readAllBytes(), UTF_8));
                byte[] bytes = json.getBytes(UTF_8);
                exchange.getResponseHeaders().set("Content-Type", "application/json");
                exchange.sendResponseHeaders(status, bytes.length == 0 ? -1 : bytes.length);
                if (bytes.length > 0) {
                    exchange.getResponseBody().write(bytes);
                }
            }
        });
    }

    private void assertApiRequest(String method, String uri) {
        assertEquals(method, request.method());
        assertEquals(uri, request.uri());
        assertEquals("Bearer test-token", request.headers().getFirst("Authorization"));
        assertEquals("application/json", request.headers().getFirst("Content-Type"));
        assertTrue(request.headers().getFirst("Accept").contains("application/json"));
    }

    @Test
    void accountReturnsOriginalJson() {
        String json = "{\"data\":{\"name\":\"홍길동\"}}";
        respond(200, json);
        assertEquals(json, new EgovXClient(baseUrl).getMe("test-token"));
        assertApiRequest("GET", "/2/users/me");
    }

    @Test
    void createSendsEscapedJsonAndAcceptsCreated() {
        respond(201, "{\"id\":\"42\"}");
        assertEquals("{\"id\":\"42\"}", new EgovXClient(baseUrl).createTweet("test-token", "한글 \"인용\"\n다음"));
        assertApiRequest("POST", "/2/tweets");
        assertEquals("{\"text\":\"한글 \\\"인용\\\"\\n다음\"}", request.body());
    }

    @Test
    void deleteEncodesOnePathSegmentAndReturnsNullForNoContent() {
        respond(204, "");
        assertNull(new EgovXClient(baseUrl).deleteTweet("test-token", "42/7?x"));
        assertApiRequest("DELETE", "/2/tweets/42%2F7%3Fx");
    }

    @Test
    void recentTweetsKeepLimitAndEncodeUserId() {
        respond(200, "[]");
        assertEquals("[]", new EgovXClient(baseUrl).getUserTweets("test-token", "user 1", 5));
        assertApiRequest("GET", "/2/users/user%201/tweets?max_results=5");
    }

    @Test
    void paginationTokenIsOneEncodedQueryValue() {
        respond(200, "[]");
        assertEquals("[]", new EgovXClient(baseUrl).getUserTweetsNext("test-token", "17", "a+b/= &%#한"));
        assertApiRequest("GET", "/2/users/17/tweets?pagination_token=a%2Bb%2F%3D%20%26%25%23%ED%95%9C");
    }

    @ParameterizedTest
    @ValueSource(ints = {429, 503})
    void apiPreservesHttpStatusAndErrorBody(int status) {
        String body = "{\"error\":\"요청 실패\"}";
        respond(status, body);
        HttpStatusCodeException error = assertThrows(HttpStatusCodeException.class,
                () -> new EgovXClient(baseUrl).getMe("test-token"));
        assertEquals(status, error.getStatusCode().value());
        assertEquals(body, error.getResponseBodyAsString());
    }

    private String authorize(EgovXOAuthService service) throws Exception {
        String url = service.getAuthorizationUrl(session, "test-client", "가 +&=");
        return UriComponentsBuilder.fromUriString(url).build().getQueryParams().getFirst("state");
    }

    @Test
    void tokenExchangeSendsUtf8BasicAuthAndFormEncodedOnce() throws Exception {
        respond(200, "{\"access_token\":\"issued\"}");
        EgovXOAuthService service = new EgovXOAuthService(baseUrl);
        String state = authorize(service);
        assertEquals("issued", service.requestAccessToken(session, "a+b&=%", state));
        assertEquals("POST", request.method());
        assertEquals("/2/oauth2/token", request.uri());
        assertEquals("Basic " + Base64.getEncoder().encodeToString("test-client:가 +&=".getBytes(UTF_8)),
                request.headers().getFirst("Authorization"));
        assertTrue(MediaType.APPLICATION_FORM_URLENCODED.isCompatibleWith(
                MediaType.parseMediaType(request.headers().getFirst("Content-Type"))));
        assertTrue(request.body().startsWith("grant_type=authorization_code&client_id=test-client"
                + "&client_secret=%EA%B0%80+%2B%26%3D"
                + "&redirect_uri=http%3A%2F%2Flocalhost%3A8080%2Fegovframe-template-common-components%2Ftwitter%2Fcallback.do"
                + "&code=a%2Bb%26%3D%25&code_verifier="));
        assertTrue(request.body().matches(".*&code_verifier=[a-zA-Z0-9_-]+"));
        assertThrows(IllegalStateException.class, () -> service.requestAccessToken(session, "code", state));
    }

    @ParameterizedTest
    @ValueSource(ints = {400, 502})
    void tokenHttpErrorBecomesCallbackFailureAndConsumesState(int status) throws Exception {
        respond(status, "{\"error\":\"failed\"}");
        EgovXOAuthService service = new EgovXOAuthService(baseUrl);
        String state = authorize(service);
        IllegalStateException error = assertThrows(IllegalStateException.class,
                () -> service.requestAccessToken(session, "code", state));
        assertEquals("토큰 발급 실패: " + HttpStatus.valueOf(status), error.getMessage());
        IllegalStateException replay = assertThrows(IllegalStateException.class,
                () -> service.requestAccessToken(session, "code", state));
        assertEquals("Invalid or expired state, cannot find oauth context", replay.getMessage());
    }

    @ParameterizedTest
    @ValueSource(strings = {"", "{}"})
    void emptyOrMissingTokenIsRejected(String body) throws Exception {
        respond(200, body);
        EgovXOAuthService service = new EgovXOAuthService(baseUrl);
        String state = authorize(service);
        IllegalStateException error = assertThrows(IllegalStateException.class,
                () -> service.requestAccessToken(session, "code", state));
        assertEquals(body.isEmpty() ? "토큰 응답이 비어 있습니다." : "토큰 응답에서 access_token을 찾을 수 없습니다. response={}",
                error.getMessage());
    }

    @Test
    void droppedApiConnectionIsAResourceAccessFailure() {
        server.createContext("/", HttpExchange::close);
        assertThrows(ResourceAccessException.class, () -> new EgovXClient(baseUrl).getMe("test-token"));
    }

    @Test
    void droppedConnectionKeepsTransportExceptionAsCause() throws Exception {
        server.createContext("/", HttpExchange::close);
        EgovXOAuthService service = new EgovXOAuthService(baseUrl);
        String state = authorize(service);
        IllegalStateException error = assertThrows(IllegalStateException.class,
                () -> service.requestAccessToken(session, "code", state));
        assertEquals("토큰 발급 통신 실패", error.getMessage());
        assertInstanceOf(ResourceAccessException.class, error.getCause());
    }
}
