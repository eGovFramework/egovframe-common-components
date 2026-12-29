package egovframework.com.cmm.web;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.nio.charset.StandardCharsets;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.web.multipart.MultipartException;
import org.springframework.web.multipart.MultipartHttpServletRequest;

/**
 * EgovMultipartResolver 의 개수 제한을 확인한다.
 * globals.properties 기준 : maxFileCount = 10 (실제 파일만), maxPartCount = 100 (폼 필드 + 파일).
 */
class EgovMultipartResolverCountLimitTest {

	private static final String BOUNDARY = "egovBoundary";

	private final EgovMultipartResolver resolver = new EgovMultipartResolver();

	@Test
	@DisplayName("게시판처럼 폼 필드가 10개를 넘어도 파일이 10개 이하이면 허용한다")
	void manyFormFieldsWithFewFilesAllowed() {
		MultipartHttpServletRequest result = resolver.resolveMultipart(request(30, 3, 0));

		assertEquals(30, result.getParameterMap().size());
		assertEquals(3, result.getMultiFileMap().size());
	}

	@Test
	@DisplayName("파일이 10개를 넘으면 차단한다")
	void moreThanMaxFilesRejected() {
		assertThrows(SecurityException.class, () -> resolver.resolveMultipart(request(5, 11, 0)));
	}

	@Test
	@DisplayName("선택하지 않은 빈 파일 입력은 파일 개수에 포함하지 않는다")
	void emptyFileInputsNotCounted() {
		MultipartHttpServletRequest result = resolver.resolveMultipart(request(5, 10, 20));

		assertEquals(30, result.getMultiFileMap().size());
	}

	@Test
	@DisplayName("전체 파트가 100개를 넘으면 파싱 단계에서 차단한다")
	void moreThanMaxPartsRejected() {
		assertThrows(MultipartException.class, () -> resolver.resolveMultipart(request(101, 0, 0)));
	}

	/** 폼 필드 fields 개, 내용 있는 .png 파일 files 개, 빈 파일 입력 emptyFiles 개로 multipart 요청을 만든다. */
	private static MockHttpServletRequest request(int fields, int files, int emptyFiles) {
		StringBuilder body = new StringBuilder();
		for (int i = 0; i < fields; i++) {
			body.append("--").append(BOUNDARY).append("\r\n")
				.append("Content-Disposition: form-data; name=\"field").append(i).append("\"\r\n\r\n")
				.append("value").append(i).append("\r\n");
		}
		for (int i = 0; i < files; i++) {
			appendFile(body, "file_" + i, "image" + i + ".png", "png-content");
		}
		for (int i = 0; i < emptyFiles; i++) {
			appendFile(body, "empty_" + i, "", "");
		}
		body.append("--").append(BOUNDARY).append("--\r\n");

		MockHttpServletRequest request = new MockHttpServletRequest("POST", "/cop/bbs/insertArticle.do");
		request.setContentType("multipart/form-data; boundary=" + BOUNDARY);
		request.setContent(body.toString().getBytes(StandardCharsets.UTF_8));
		return request;
	}

	private static void appendFile(StringBuilder body, String name, String fileName, String content) {
		body.append("--").append(BOUNDARY).append("\r\n")
			.append("Content-Disposition: form-data; name=\"").append(name)
			.append("\"; filename=\"").append(fileName).append("\"\r\n")
			.append("Content-Type: application/octet-stream\r\n\r\n")
			.append(content).append("\r\n");
	}
}
