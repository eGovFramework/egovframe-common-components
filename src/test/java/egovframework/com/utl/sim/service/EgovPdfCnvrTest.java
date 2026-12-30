package egovframework.com.utl.sim.service;

import static org.junit.jupiter.api.Assertions.assertAll;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assumptions.assumeFalse;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

import java.io.File;
import java.io.IOException;
import java.lang.reflect.Proxy;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.TimeUnit;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.MethodOrderer;
import org.junit.jupiter.api.Order;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestMethodOrder;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.mock.web.MockMultipartFile;
import org.springframework.web.multipart.MultipartFile;
import org.springframework.web.multipart.MultipartHttpServletRequest;

import egovframework.com.cmm.service.EgovProperties;

/**
 * EgovPdfCnvr 통합 테스트
 *
 * <p>기존 운영 방식대로 8100 포트에 미리 떠 있는 office 프로세스에 붙어 변환하는지 확인한다.
 * 저장 파일명에는 확장자가 없으므로, 업로드 원본 파일명(sample.rtf)으로 정한 입력 형식을 넘겨야 변환된다.
 * jodconverter 2.2.1 이 모르는 형식은 저장하지 않고 false 를 돌려줘야 한다.
 * soffice·pdftotext 가 PATH 에 없으면 건너뛴다.</p>
 *
 * <p>spring-test 의 Mock 요청 객체는 Servlet 6.0 을 요구하므로(기본 빌드는 5.0) JDK Proxy 스텁을 쓴다.
 * getPDF 는 response 를 쓰지 않아 null 을 넘긴다.</p>
 */
@DisplayName("EgovPdfCnvr 테스트")
@TestMethodOrder(MethodOrderer.OrderAnnotation.class)
class EgovPdfCnvrTest {

	private static final int PORT = 8100;
	private static final String WORD = "EgovPdfCnvrMarker";

	private static Process office;

	@AfterAll
	static void stopOffice() {
		if (office != null) {
			office.destroyForcibly();
		}
	}

	@Test
	@Order(1)
	@DisplayName("8100 에 office 가 없으면 업로드 원본을 지우고 false 를 돌려준다")
	void returnsFalseWhenNoOffice() throws Exception {
		assumeFalse(isListening(), "8100 이 이미 사용 중");
		File store = new File(EgovProperties.getProperty("Globals.fileStorePath"));
		List<String> before = list(store);

		long start = System.nanoTime();
		boolean status = EgovPdfCnvr.getPDF("noOffice", multipartRequest(), null);

		assertFalse(status);
		assertTrue(TimeUnit.NANOSECONDS.toSeconds(System.nanoTime() - start) < 30, "연결 실패 판정이 30초 안에 끝나야 한다");
		assertEquals(before, list(store), "저장 폴더에 남은 파일");
	}

	@Test
	@Order(2)
	@DisplayName("8100 에 떠 있는 office 에 붙어 rtf 를 PDF 로 바꾼다")
	void convertsRtfWithExistingOffice() throws Exception {
		assumeTrue(onPath("soffice") && onPath("pdftotext"), "soffice/pdftotext 없음");
		startOfficeOn8100();

		String target = "pdfCnvrTest" + System.nanoTime();
		File pdf = new File(EgovProperties.getProperty("Globals.fileStorePath"), target + ".pdf");
		try {
			boolean status = EgovPdfCnvr.getPDF(target, multipartRequest(), null);

			assertTrue(status, "getPDF 반환값");
			assertTrue(pdf.isFile(), "PDF 생성: " + pdf.getAbsolutePath());
			byte[] head = new byte[4];
			System.arraycopy(Files.readAllBytes(pdf.toPath()), 0, head, 0, 4);
			assertEquals("%PDF", new String(head, StandardCharsets.US_ASCII));
			assertTrue(pdfText(pdf).contains(WORD), "PDF 본문에 원문 단어");
			// 남이 띄운 프로세스는 변환 뒤에도 살아 있어야 한다(기존 운영 방식)
			assertTrue(office.isAlive() && isListening(), "office 프로세스 유지");
		} finally {
			Files.deleteIfExists(pdf.toPath());
		}
	}

	@ParameterizedTest
	@ValueSource(strings = { "sample.jsp", "sample.docx" })
	@Order(3)
	@DisplayName("모르는 형식은 저장하지 않고 false 를 돌려준다")
	void rejectsUnknownFormatWithoutStoring(String fileName) throws Exception {
		File store = new File(EgovProperties.getProperty("Globals.fileStorePath"));
		List<String> before = list(store);

		boolean status = EgovPdfCnvr.getPDF("unknownFormat", multipartRequest(fileName), null);

		assertFalse(status);
		assertEquals(before, list(store), "저장 폴더에 남은 파일");
	}

	@Test
	@Order(4)
	@DisplayName("변환 중 예외가 나도 업로드 원본을 지우고 연결을 닫는다")
	void cleansUpWhenConversionFails() throws Exception {
		assumeTrue(onPath("soffice"), "soffice 없음");
		startOfficeOn8100();
		File store = new File(EgovProperties.getProperty("Globals.fileStorePath"));
		List<String> before = list(store);
		long connections = officeConnections();

		// LibreOffice가 확장자와 다른 입력도 변환할 수 있어 출력 경로의 부모를 일반 파일로 만듭니다.
		Files.createDirectories(store.toPath());
		File blocker = File.createTempFile("pdfCnvr", ".tmp", store);
		RuntimeException e;
		try {
			e = assertThrows(RuntimeException.class,
				() -> EgovPdfCnvr.getPDF(blocker.getName() + "/output", multipartRequest(), null));
		} finally {
			Files.delete(blocker.toPath());
		}

		assertAll(e.toString(),
			() -> assertEquals(before, list(store), "저장 폴더에 남은 파일"),
			() -> assertTrue(connections < 0 || connections == officeConnections(), "8100 에 남은 연결 수 (변환 전 " + connections + ", 후 " + officeConnections() + ")"));
	}

	/** /proc/net/tcp, tcp6 에서 8100 으로 붙어 있는(ESTABLISHED) 연결 수. 못 읽으면 -1 */
	private static long officeConnections() {
		long count = 0;
		for (String table : List.of("/proc/net/tcp", "/proc/net/tcp6")) {
			try {
				count += Files.readAllLines(new File(table).toPath()).stream()
					.map(line -> line.trim().split("\\s+"))
					.filter(f -> f.length > 3 && f[2].endsWith(":" + String.format("%04X", PORT)) && "01".equals(f[3]))
					.count();
			} catch (IOException e) {
				return -1;
			}
		}
		return count;
	}

	private static List<String> list(File dir) {
		String[] names = dir.list();
		return names == null ? List.of() : Arrays.stream(names).sorted().toList();
	}

	private static MultipartHttpServletRequest multipartRequest() throws IOException {
		return multipartRequest("sample.rtf");
	}

	private static MultipartHttpServletRequest multipartRequest(String fileName) throws IOException {
		MultipartFile file = new MockMultipartFile("file", fileName, "application/octet-stream",
			("{\\rtf1\\ansi " + WORD + "}").getBytes(StandardCharsets.US_ASCII));
		return (MultipartHttpServletRequest) Proxy.newProxyInstance(EgovPdfCnvrTest.class.getClassLoader(),
			new Class<?>[] { MultipartHttpServletRequest.class }, (proxy, method, args) -> {
				switch (method.getName()) {
					case "getFileNames":
						return List.of("file").iterator();
					case "getFile":
						return "file".equals(args[0]) ? file : null;
					default:
						throw new UnsupportedOperationException(method.getName());
				}
			});
	}

	private static void startOfficeOn8100() throws Exception {
		if (isListening()) {
			return;
		}
		File profile = Files.createTempDirectory("lo-profile").toFile();
		office = new ProcessBuilder("soffice", "--headless", "--invisible", "--nologo", "--norestore",
			"-env:UserInstallation=" + profile.toURI(), "--accept=socket,host=127.0.0.1,port=" + PORT + ";urp;")
			.redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.DISCARD).start();
		for (int i = 0; i < 120 && !isListening(); i++) {
			Thread.sleep(500);
		}
		assumeTrue(isListening(), "soffice 가 8100 에서 대기하지 않음");
	}

	private static boolean isListening() {
		try (Socket socket = new Socket()) {
			socket.connect(new InetSocketAddress("127.0.0.1", PORT), 500);
			return true;
		} catch (IOException e) {
			return false;
		}
	}

	private static boolean onPath(String command) {
		try {
			return new ProcessBuilder("which", command).start().waitFor() == 0;
		} catch (IOException | InterruptedException e) {
			return false;
		}
	}

	private static String pdfText(File pdf) throws Exception {
		Process p = new ProcessBuilder("pdftotext", pdf.getAbsolutePath(), "-").redirectErrorStream(true).start();
		String text = new String(p.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
		p.waitFor();
		return text;
	}
}
