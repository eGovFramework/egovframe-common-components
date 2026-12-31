package egovframework.com.cmm.service;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;

import java.io.File;
import java.io.IOException;
import java.lang.reflect.Proxy;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.mock.web.MockHttpServletResponse;
import org.springframework.mock.web.MockMultipartFile;

import jakarta.servlet.http.HttpServletRequest;

class EgovFileMngUtilUploadDownTest {

	private static final byte[] CONTENT = "upload-down".getBytes(StandardCharsets.UTF_8);

	private final MockHttpServletResponse response = new MockHttpServletResponse();
	private String storedName;

	@BeforeEach
	void upload() {
		storedName = EgovFileMngUtil.uploadFile(new MockMultipartFile("file", "a.txt", "text/plain", CONTENT))
				.get(Globals.UPLOAD_FILE_NM);
	}

	@AfterEach
	void deleteUploaded() throws IOException {
		Files.deleteIfExists(new File(EgovProperties.getProperty("Globals.fileStorePath"), storedName).toPath());
	}

	@Test
	void downFile_byRequestAttribute_returnsUploadedFile() {
		EgovFileMngUtil.downFile(request("한 글.PDF"), response);

		assertEquals("application/pdf", response.getContentType());
		assertEquals("attachment; filename=\"_ _.PDF\"; filename*=UTF-8''%ED%95%9C%20%EA%B8%80.PDF",
				response.getHeader("Content-Disposition"));
		assertArrayEquals(CONTENT, response.getContentAsByteArray());
	}

	@Test
	void downFile_withoutOriginalName_returnsAttachment() {
		EgovFileMngUtil.downFile(request(null), response);

		assertEquals("application/octet-stream", response.getContentType());
		assertEquals("attachment", response.getHeader("Content-Disposition"));
		assertArrayEquals(CONTENT, response.getContentAsByteArray());
	}

	@Test
	void downFile_byStoredName_returnsUploadedFile() {
		new EgovFileMngUtil().downFile(response, storedName, "photo 1.jpg");

		assertEquals("image/jpeg", response.getContentType());
		assertEquals("attachment; filename=\"photo 1.jpg\"", response.getHeader("Content-Disposition"));
		assertArrayEquals(CONTENT, response.getContentAsByteArray());
	}

	private HttpServletRequest request(String originalName) {
		return (HttpServletRequest) Proxy.newProxyInstance(HttpServletRequest.class.getClassLoader(),
				new Class<?>[] { HttpServletRequest.class }, (proxy, method, args) -> {
					if ("getAttribute".equals(method.getName())) {
						if ("downFile".equals(args[0])) {
							return storedName;
						}
						if ("orginFile".equals(args[0])) {
							return originalName;
						}
					}
					return null;
				});
	}
}
