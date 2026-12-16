package egovframework.com.cmm.service;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.lang.reflect.Proxy;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.mock.web.MockMultipartFile;

import jakarta.servlet.ServletOutputStream;
import jakarta.servlet.WriteListener;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;

class EgovFileMngUtilUploadDownTest {

	private static final byte[] CONTENT = "upload-down".getBytes(StandardCharsets.UTF_8);

	private final ByteArrayOutputStream body = new ByteArrayOutputStream();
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
		HttpServletRequest request = stub(HttpServletRequest.class, "getAttribute", "downFile", storedName);

		EgovFileMngUtil.downFile(request, response());

		assertArrayEquals(CONTENT, body.toByteArray());
	}

	@Test
	void downFile_byStoredName_returnsUploadedFile() {
		new EgovFileMngUtil().downFile(response(), storedName, "a.txt");

		assertArrayEquals(CONTENT, body.toByteArray());
	}

	private HttpServletResponse response() {
		return stub(HttpServletResponse.class, "getOutputStream", null, new ServletOutputStream() {
			@Override
			public void write(int b) {
				body.write(b);
			}

			@Override
			public boolean isReady() {
				return true;
			}

			@Override
			public void setWriteListener(WriteListener writeListener) {
			}
		});
	}

	private static <T> T stub(Class<T> type, String methodName, Object argument, Object result) {
		return type.cast(Proxy.newProxyInstance(type.getClassLoader(), new Class<?>[] { type },
				(proxy, method, args) -> methodName.equals(method.getName())
						&& (argument == null || argument.equals(args[0])) ? result : null));
	}
}
