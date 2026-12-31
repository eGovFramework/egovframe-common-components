package egovframework.com.cmm;

import static org.junit.jupiter.api.Assertions.assertEquals;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.springframework.mock.web.MockHttpServletResponse;

class EgovDownloadHeadersTest {

	private final MockHttpServletResponse response = new MockHttpServletResponse();

	@ParameterizedTest
	@CsvSource({ "report.PDF, application/pdf", "photo.jpg, image/jpeg", "photo.JPEG, image/jpeg",
			"sample.unknown, application/octet-stream", "report.pdf.bak, application/octet-stream",
			"README, application/octet-stream" })
	void selectsTypeByOriginalExtension(String name, String expected) {
		EgovDownloadHeaders.apply(response, name);

		assertEquals(expected, response.getContentType());
	}

	@Test
	void distinguishesSpacesFromLiteralPlusAndPercentEscapes() {
		EgovDownloadHeaders.apply(response, "A+B %20.pdf");

		assertEquals("attachment; filename=\"A_B _20.pdf\"; filename*=UTF-8''A%2BB%20%2520.pdf",
				response.getHeader("Content-Disposition"));
	}

	@Test
	void stripsLineBreaksAndEncodesQuotes() {
		EgovDownloadHeaders.apply(response, "a\r\nb\".pdf");

		assertEquals("attachment; filename=\"ab_.pdf\"; filename*=UTF-8''ab%22.pdf",
				response.getHeader("Content-Disposition"));
	}

	@Test
	void setsMailXmlTypeAndPreservesFileName() {
		EgovDownloadHeaders.applyMailXml(response, "mail.xml");

		assertEquals("application/xml;charset=UTF-8", response.getContentType());
		assertEquals("attachment; filename=\"mail.xml\"", response.getHeader("Content-Disposition"));
	}
}
