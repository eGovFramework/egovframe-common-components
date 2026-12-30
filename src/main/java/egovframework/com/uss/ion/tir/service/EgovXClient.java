package egovframework.com.uss.ion.tir.service;

import java.util.Collections;
import java.util.function.Consumer;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.stereotype.Component;
import org.springframework.web.client.HttpStatusCodeException;
import org.springframework.web.client.RestClient;

/**
 * Twitter(X) REST API를 직접 호출하는 HTTP 클라이언트 컴포넌트.
 */
@Component
public class EgovXClient {

    private static final Logger LOGGER = LoggerFactory.getLogger(EgovXClient.class);

    private final RestClient restClient;

    public EgovXClient() {
        this(EgovXRestClient.BASE_URL);
    }

    EgovXClient(String baseUrl) {
        this.restClient = EgovXRestClient.create(baseUrl);
    }

    private static Consumer<HttpHeaders> bearerHeaders(String bearerToken) {
        return headers -> {
            headers.setBearerAuth(bearerToken);
            headers.setContentType(MediaType.APPLICATION_JSON);
        };
    }

    /**
     * 내 계정 정보를 조회한다.
     *
     * @param bearerToken OAuth 액세스 토큰
     * @return 계정 정보 JSON 문자열
     */
    public String getMe(String bearerToken) {
        LOGGER.info("=== Twitter API CALL START ===");
        LOGGER.info("URL = /users/me");

        try {
            ResponseEntity<String> response = EgovXRestClient.exchange(restClient.get()
                    .uri("/users/me")
                    .headers(bearerHeaders(bearerToken)));

            LOGGER.info("STATUS = {}", response.getStatusCode());
            LOGGER.info("BODY = {}", response.getBody());

            return response.getBody();
        } catch (HttpStatusCodeException e) {
            LOGGER.error("API ERROR STATUS = {}", e.getStatusCode());
            LOGGER.error("API ERROR BODY = {}", e.getResponseBodyAsString());
            throw e;
        }
    }

    /**
     * 트윗을 등록한다.
     *
     * @param bearerToken OAuth 액세스 토큰
     * @param text 등록할 트윗 본문
     * @return 등록 결과 JSON 문자열
     */
    public String createTweet(String bearerToken, String text) {
        return EgovXRestClient.exchange(restClient.post()
                .uri("/tweets")
                .headers(bearerHeaders(bearerToken))
                .body(Collections.singletonMap("text", text))).getBody();
    }

    /**
     * 트윗을 삭제한다.
     *
     * @param bearerToken OAuth 액세스 토큰
     * @param tweetId 삭제할 트윗 ID
     * @return 삭제 결과 JSON 문자열
     */
    public String deleteTweet(String bearerToken, String tweetId) {
        return EgovXRestClient.exchange(restClient.delete()
                .uri("/tweets/{tweetId}", tweetId)
                .headers(bearerHeaders(bearerToken))).getBody();
    }

    /**
     * 사용자의 최근 트윗 목록을 조회한다.
     *
     * @param bearerToken OAuth 액세스 토큰
     * @param userId 조회 대상 사용자 ID
     * @param maxResults 조회 건수
     * @return 트윗 목록 JSON 문자열
     */
    public String getUserTweets(String bearerToken, String userId, int maxResults) {
        return EgovXRestClient.exchange(restClient.get()
                .uri("/users/{userId}/tweets?max_results={maxResults}", userId, maxResults)
                .headers(bearerHeaders(bearerToken))).getBody();
    }

    /**
     * pagination token으로 다음 트윗 목록을 조회한다.
     *
     * @param bearerToken OAuth 액세스 토큰
     * @param userId 조회 대상 사용자 ID
     * @param paginationToken 다음 페이지 조회 토큰
     * @return 다음 트윗 목록 JSON 문자열
     */
    public String getUserTweetsNext(String bearerToken, String userId, String paginationToken) {
        return EgovXRestClient.exchange(restClient.get()
                .uri("/users/{userId}/tweets?pagination_token={token}", userId, paginationToken)
                .headers(bearerHeaders(bearerToken))).getBody();
    }
}
