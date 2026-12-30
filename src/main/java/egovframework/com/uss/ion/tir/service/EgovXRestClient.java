package egovframework.com.uss.ion.tir.service;

import java.io.IOException;
import java.time.Duration;

import org.springframework.http.HttpHeaders;
import org.springframework.http.ResponseEntity;
import org.springframework.http.client.SimpleClientHttpRequestFactory;
import org.springframework.web.client.ResourceAccessException;
import org.springframework.web.client.RestClient;
import org.springframework.web.client.RestClientException;

final class EgovXRestClient {

    static final String BASE_URL = "https://api.x.com/2";

    private EgovXRestClient() {
    }

    static RestClient create(String baseUrl) {
        SimpleClientHttpRequestFactory factory = new SimpleClientHttpRequestFactory();
        factory.setConnectTimeout(Duration.ofSeconds(5));
        factory.setReadTimeout(Duration.ofSeconds(30));
        return RestClient.builder()
                .baseUrl(baseUrl)
                .requestFactory(factory)
                .defaultHeader(HttpHeaders.ACCEPT, "text/plain, application/json, application/*+json, */*")
                .build();
    }

    static ResponseEntity<String> exchange(RestClient.RequestHeadersSpec<?> request) {
        try {
            return request.retrieve().toEntity(String.class);
        } catch (RestClientException e) {
            // 응답 상태를 읽는 중 연결이 끊기면 RestClient가 I/O 오류를 일반 응답 변환 오류로 감쌉니다.
            if (!(e instanceof ResourceAccessException) && e.getCause() instanceof IOException cause) {
                throw new ResourceAccessException("X API 응답 수신 실패", cause);
            }
            throw e;
        }
    }
}
