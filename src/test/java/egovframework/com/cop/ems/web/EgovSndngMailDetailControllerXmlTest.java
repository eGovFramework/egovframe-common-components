package egovframework.com.cop.ems.web;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.io.PrintWriter;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Proxy;
import java.nio.file.Files;
import java.util.Collections;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.test.util.ReflectionTestUtils;
import org.springframework.ui.ModelMap;

import egovframework.com.cmm.LoginVO;
import egovframework.com.cmm.service.EgovProperties;
import egovframework.com.cmm.service.EgovUserDetailsService;
import egovframework.com.cmm.util.EgovUserDetailsHelper;
import egovframework.com.cop.ems.service.EgovSndngMailDetailService;
import egovframework.com.cop.ems.service.SndngMailVO;
import egovframework.com.utl.sim.service.EgovXMLDoc;
import jakarta.servlet.ServletOutputStream;
import jakarta.servlet.WriteListener;
import jakarta.servlet.http.HttpServletResponse;

class EgovSndngMailDetailControllerXmlTest {

	private static final String LOGIN_ID = "dsptchUser";
	private static final String MSSAGE_ID = "MSG_XML_DOWNLOAD_TEST";

	private final File xmlFile = new File(EgovProperties.getProperty("Globals.fileStorePath"), MSSAGE_ID + ".xml");
	private final ByteArrayOutputStream body = new ByteArrayOutputStream();

	@BeforeEach
	void setUp() {
		LoginVO loginVO = new LoginVO();
		loginVO.setId(LOGIN_ID);
		loginVO.setUniqId(LOGIN_ID);
		new EgovUserDetailsHelper().setEgovUserDetailsService(stub(EgovUserDetailsService.class, (proxy, method, args) -> {
			switch (method.getName()) {
			case "isAuthenticated":
				return Boolean.TRUE;
			case "getAuthenticatedUser":
				return loginVO;
			case "getAuthorities":
				return Collections.emptyList();
			default:
				return null;
			}
		}));
		EgovXMLDoc.writeElementsToXML("sndngMail", Collections.singletonMap("mssageId", MSSAGE_ID), MSSAGE_ID + ".xml");
	}

	@AfterEach
	void tearDown() throws IOException {
		new EgovUserDetailsHelper().setEgovUserDetailsService(null);
		Files.deleteIfExists(xmlFile.toPath());
	}

	@Test
	void selectSndngMailXml_returnsStoredXml() throws IOException {
		SndngMailVO mail = new SndngMailVO();
		mail.setMssageId(MSSAGE_ID);
		mail.setDsptchPerson(LOGIN_ID);
		EgovSndngMailDetailController controller = new EgovSndngMailDetailController();
		ReflectionTestUtils.setField(controller, "sndngMailDetailService", stub(EgovSndngMailDetailService.class,
				(proxy, method, args) -> "selectSndngMail".equals(method.getName()) ? mail : null));

		controller.selectSndngMailXml(mail, response(), new ModelMap());

		assertArrayEquals(Files.readAllBytes(xmlFile.toPath()), body.toByteArray(), () -> "응답 본문: " + body);
	}

	private HttpServletResponse response() {
		PrintWriter writer = new PrintWriter(body);
		ServletOutputStream out = new ServletOutputStream() {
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
				throw new UnsupportedOperationException();
			}
		};
		return stub(HttpServletResponse.class, (proxy, method, args) -> {
			switch (method.getName()) {
			case "getOutputStream":
				return out;
			case "getWriter":
				return writer;
			default:
				return null;
			}
		});
	}

	private static <T> T stub(Class<T> type, InvocationHandler handler) {
		return type.cast(Proxy.newProxyInstance(type.getClassLoader(), new Class<?>[] { type }, handler));
	}
}
